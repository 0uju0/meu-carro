-- Tanque Cheio v2: contas por e-mail, carros com código único, família, assinatura, chamados, histórico público, notificações
create extension if not exists pgcrypto with schema extensions;

alter table public.garagens add column if not exists codigo text unique;

create table if not exists public.membros(
  garagem_id bigint not null references public.garagens(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  papel text not null default 'familia' check (papel in ('dono','familia')),
  criado_em timestamptz not null default now(),
  primary key (garagem_id, user_id)
);
create index if not exists membros_user on public.membros(user_id);

create table if not exists public.assinaturas(
  user_id uuid primary key references auth.users(id) on delete cascade,
  status text not null default 'teste' check (status in ('teste','ativa','atrasada','cancelada')),
  teste_ate timestamptz not null default now() + interval '7 days',
  periodo_fim timestamptz,
  stripe_cliente text,
  stripe_assinatura text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.chamados(
  id bigint generated always as identity primary key,
  user_id uuid references auth.users(id) on delete set null,
  email text,
  garagem_id bigint references public.garagens(id) on delete set null,
  tipo text not null default 'problema' check (tipo in ('problema','reclamacao','sugestao','outro')),
  mensagem text not null,
  status text not null default 'aberto' check (status in ('aberto','andamento','resolvido')),
  resposta text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.compartilhamentos(
  token text primary key,
  garagem_id bigint not null references public.garagens(id) on delete cascade,
  criado_por uuid references auth.users(id) on delete set null,
  opcoes jsonb not null default '{}'::jsonb,
  ativo boolean not null default true,
  acessos integer not null default 0,
  criado_em timestamptz not null default now()
);

create table if not exists public.push_inscricoes(
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  criado_em timestamptz not null default now()
);

create table if not exists public.avisos_enviados(
  chave text primary key,
  enviado_em timestamptz not null default now()
);

create table if not exists public.config(
  chave text primary key,
  valor text not null
);
insert into public.config(chave, valor) values ('cron_segredo', encode(extensions.gen_random_bytes(24),'hex')) on conflict do nothing;

alter table public.membros enable row level security;
alter table public.assinaturas enable row level security;
alter table public.chamados enable row level security;
alter table public.compartilhamentos enable row level security;
alter table public.push_inscricoes enable row level security;
alter table public.avisos_enviados enable row level security;
alter table public.config enable row level security;
revoke all on public.membros, public.assinaturas, public.chamados, public.compartilhamentos,
  public.push_inscricoes, public.avisos_enviados, public.config from anon, authenticated;

-- o acesso antigo só por código (sem conta) deixa de existir
drop function if exists public.carro_novo(jsonb);
drop function if exists public.carro_ler(text);
drop function if exists public.carro_salvar(text, jsonb, integer);

-- ---------- internas ----------
create or replace function public.conta_ativa(p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select status = 'ativa' or (status = 'teste' and teste_ate > now()) or (periodo_fim is not null and periodo_fim > now())
                   from public.assinaturas where user_id = p_user), false)
$$;

create or replace function public.carro_liberado(p_garagem bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.membros m where m.garagem_id = p_garagem and m.papel = 'dono' and public.conta_ativa(m.user_id))
$$;

create or replace function public.eu_papel(p_garagem bigint) returns text
language sql stable security definer set search_path = public as $$
  select papel from public.membros where garagem_id = p_garagem and user_id = auth.uid()
$$;

create or replace function public.novo_token() returns text
language sql volatile set search_path = public, extensions as $$
  select replace(replace(replace(encode(extensions.gen_random_bytes(18),'base64'),'+','-'),'/','_'),'=','')
$$;

-- ---------- conta ----------
create or replace function public.minha_conta() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare u uuid := auth.uid(); a public.assinaturas;
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  insert into public.assinaturas(user_id) values (u) on conflict (user_id) do nothing;
  select * into a from public.assinaturas where user_id = u;
  return jsonb_build_object(
    'email', (select email from auth.users where id = u),
    'assinatura', jsonb_build_object('status', a.status, 'teste_ate', a.teste_ate, 'periodo_fim', a.periodo_fim,
                                     'ativa', public.conta_ativa(u), 'tem_cartao', a.stripe_assinatura is not null),
    'carros', coalesce((select jsonb_agg(jsonb_build_object(
        'id', g.id, 'nome', g.dados->'v'->>'nome', 'modelo', g.dados->'v'->>'modelo', 'placa', g.dados->'v'->>'placa',
        'papel', m.papel, 'versao', g.versao, 'atualizado_em', g.atualizado_em, 'liberado', public.carro_liberado(g.id)) order by m.criado_em)
      from public.membros m join public.garagens g on g.id = m.garagem_id where m.user_id = u), '[]'::jsonb));
end $$;

-- ---------- carros ----------
create or replace function public.carro_criar(p_dados jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare u uuid := auth.uid(); c text; gid bigint; tentativas int := 0;
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  perform public.minha_conta();
  if not public.conta_ativa(u) then return jsonb_build_object('erro','assinatura'); end if;
  if (select count(*) from public.membros where user_id = u and papel = 'dono') >= 10 then return jsonb_build_object('erro','limite'); end if;
  if p_dados is null or jsonb_typeof(p_dados) <> 'object' then p_dados := '{}'::jsonb; end if;
  if pg_column_size(p_dados) > 2000000 then return jsonb_build_object('erro','tamanho'); end if;
  loop
    c := public.carro_gerar_codigo();
    begin
      insert into public.garagens(codigo_hash, codigo, dados, situacao) values (public.carro_hash(c), c, p_dados, 'ativo') returning id into gid;
      exit;
    exception when unique_violation then
      tentativas := tentativas + 1; if tentativas > 5 then raise; end if;
    end;
  end loop;
  insert into public.membros(garagem_id, user_id, papel) values (gid, u, 'dono');
  return jsonb_build_object('ok', true, 'id', gid, 'codigo', c, 'versao', 1);
end $$;

create or replace function public.carro_entrar(p_codigo text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare u uuid := auth.uid(); g public.garagens; tem_dono boolean; p text;
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  perform public.minha_conta();
  select * into g from public.garagens where codigo_hash = public.carro_hash(p_codigo);
  if not found then return jsonb_build_object('erro','codigo'); end if;
  select papel into p from public.membros where garagem_id = g.id and user_id = u;
  if p is not null then return jsonb_build_object('ok', true, 'id', g.id, 'papel', p); end if;
  tem_dono := exists(select 1 from public.membros where garagem_id = g.id and papel = 'dono');
  if not tem_dono then
    if not public.conta_ativa(u) then return jsonb_build_object('erro','assinatura'); end if;
    insert into public.membros(garagem_id, user_id, papel) values (g.id, u, 'dono');
    update public.garagens set atualizado_em = now() where id = g.id;
    return jsonb_build_object('ok', true, 'id', g.id, 'papel', 'dono');
  end if;
  if (select count(*) from public.membros where garagem_id = g.id) >= 8 then return jsonb_build_object('erro','limite'); end if;
  insert into public.membros(garagem_id, user_id, papel) values (g.id, u, 'familia');
  return jsonb_build_object('ok', true, 'id', g.id, 'papel', 'familia');
end $$;

create or replace function public.carro_dados(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g public.garagens; p text := public.eu_papel(p_id);
begin
  if p is null then return jsonb_build_object('erro','acesso'); end if;
  if not public.carro_liberado(p_id) then return jsonb_build_object('erro','assinatura', 'papel', p); end if;
  select * into g from public.garagens where id = p_id;
  return jsonb_build_object('ok', true, 'versao', g.versao, 'dados', g.dados, 'papel', p, 'codigo', g.codigo);
end $$;

create or replace function public.carro_salvar(p_id bigint, p_dados jsonb, p_versao integer) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare g public.garagens;
begin
  if public.eu_papel(p_id) is null then return jsonb_build_object('ok',false,'erro','acesso'); end if;
  if not public.carro_liberado(p_id) then return jsonb_build_object('ok',false,'erro','assinatura'); end if;
  if p_dados is null or jsonb_typeof(p_dados) <> 'object' then return jsonb_build_object('ok',false,'erro','dados'); end if;
  if pg_column_size(p_dados) > 2000000 then return jsonb_build_object('ok',false,'erro','tamanho'); end if;
  select * into g from public.garagens where id = p_id for update;
  if g.versao <> coalesce(p_versao,-1) then
    return jsonb_build_object('ok',false,'erro','versao','versao',g.versao,'dados',g.dados);
  end if;
  update public.garagens set dados = p_dados, versao = versao + 1, atualizado_em = now() where id = p_id;
  return jsonb_build_object('ok',true,'versao',g.versao + 1);
end $$;

create or replace function public.carro_membros(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if public.eu_papel(p_id) is null then return jsonb_build_object('erro','acesso'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email, 'papel', m.papel, 'eu', m.user_id = auth.uid(), 'desde', m.criado_em) order by m.criado_em)
    from public.membros m join auth.users u on u.id = m.user_id where m.garagem_id = p_id), '[]'::jsonb);
end $$;

create or replace function public.carro_remover_membro(p_id bigint, p_user uuid) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  if coalesce(public.eu_papel(p_id),'') <> 'dono' then return jsonb_build_object('erro','dono'); end if;
  if p_user = auth.uid() then return jsonb_build_object('erro','proprio'); end if;
  delete from public.membros where garagem_id = p_id and user_id = p_user;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.carro_sair(p_id bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare p text := public.eu_papel(p_id); prox uuid;
begin
  if p is null then return jsonb_build_object('erro','acesso'); end if;
  delete from public.membros where garagem_id = p_id and user_id = auth.uid();
  if p = 'dono' then
    select user_id into prox from public.membros where garagem_id = p_id order by criado_em limit 1;
    if prox is not null then update public.membros set papel = 'dono' where garagem_id = p_id and user_id = prox; end if;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.carro_novo_codigo(p_id bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare c text;
begin
  if coalesce(public.eu_papel(p_id),'') <> 'dono' then return jsonb_build_object('erro','dono'); end if;
  c := public.carro_gerar_codigo();
  update public.garagens set codigo = c, codigo_hash = public.carro_hash(c) where id = p_id;
  return jsonb_build_object('ok', true, 'codigo', c);
end $$;

-- venda: todos perdem o acesso, os links públicos são desligados e sai um código novo para o comprador
create or replace function public.carro_vendido(p_id bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare c text;
begin
  if coalesce(public.eu_papel(p_id),'') <> 'dono' then return jsonb_build_object('erro','dono'); end if;
  c := public.carro_gerar_codigo();
  update public.garagens set codigo = c, codigo_hash = public.carro_hash(c), atualizado_em = now() where id = p_id;
  update public.compartilhamentos set ativo = false where garagem_id = p_id;
  delete from public.membros where garagem_id = p_id;
  return jsonb_build_object('ok', true, 'codigo', c);
end $$;

-- ---------- histórico público (venda) ----------
create or replace function public.historico_criar(p_id bigint, p_opcoes jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare t text := public.novo_token();
begin
  if public.eu_papel(p_id) is null then return jsonb_build_object('erro','acesso'); end if;
  insert into public.compartilhamentos(token, garagem_id, criado_por, opcoes) values (t, p_id, auth.uid(), coalesce(p_opcoes,'{}'::jsonb));
  return jsonb_build_object('ok', true, 'token', t);
end $$;

create or replace function public.historico_listar(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if public.eu_papel(p_id) is null then return jsonb_build_object('erro','acesso'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('token', token, 'opcoes', opcoes, 'acessos', acessos, 'criado_em', criado_em) order by criado_em desc)
    from public.compartilhamentos where garagem_id = p_id and ativo), '[]'::jsonb);
end $$;

create or replace function public.historico_desativar(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare gid bigint;
begin
  select garagem_id into gid from public.compartilhamentos where token = p_token;
  if gid is null or public.eu_papel(gid) is null then return jsonb_build_object('erro','acesso'); end if;
  update public.compartilhamentos set ativo = false where token = p_token;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.historico_ver(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare s public.compartilhamentos; d jsonb; o jsonb; v jsonb; g jsonb; a jsonb;
begin
  select * into s from public.compartilhamentos where token = p_token and ativo;
  if not found then return jsonb_build_object('erro','link'); end if;
  update public.compartilhamentos set acessos = acessos + 1 where token = p_token;
  select dados into d from public.garagens where id = s.garagem_id;
  o := s.opcoes;
  v := jsonb_build_object('nome', d->'v'->>'nome', 'modelo', d->'v'->>'modelo',
        'placa', case when coalesce((o->>'placa')::boolean, false) then d->'v'->>'placa' else null end);
  g := coalesce((select jsonb_agg(jsonb_build_object('data', x->>'data', 'cat', x->>'cat', 'desc', x->>'desc', 'km', x->'km',
        'valor', case when coalesce((o->>'valores')::boolean, true) then x->'valor' else null end) order by x->>'data')
       from jsonb_array_elements(case when jsonb_typeof(d->'g')='array' then d->'g' else '[]' end) x), '[]');
  a := coalesce((select jsonb_agg(jsonb_build_object('data', x->>'data', 'km', x->'km', 'litros', x->'litros', 'cheio', x->'cheio', 'tipo', x->>'tipo',
        'total', case when coalesce((o->>'valores')::boolean, true) then x->'total' else null end) order by (x->>'km')::numeric)
       from jsonb_array_elements(case when jsonb_typeof(d->'a')='array' then d->'a' else '[]' end) x), '[]');
  return jsonb_build_object('ok', true, 'v', v, 'g', g, 'a', a,
    'l', case when jsonb_typeof(d->'l')='array' then d->'l' else '[]' end,
    'opcoes', o, 'gerado_em', s.criado_em, 'consultado_em', now());
end $$;

-- ---------- suporte ----------
create or replace function public.chamado_abrir(p_tipo text, p_mensagem text, p_garagem bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare u uuid := auth.uid(); i bigint;
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  if coalesce(length(trim(p_mensagem)),0) < 5 then return jsonb_build_object('erro','mensagem'); end if;
  if p_tipo not in ('problema','reclamacao','sugestao','outro') then p_tipo := 'outro'; end if;
  if (select count(*) from public.chamados where user_id = u and criado_em > now() - interval '1 day') >= 10 then return jsonb_build_object('erro','limite'); end if;
  if p_garagem is not null and public.eu_papel(p_garagem) is null then p_garagem := null; end if;
  insert into public.chamados(user_id, email, garagem_id, tipo, mensagem)
    values (u, (select email from auth.users where id = u), p_garagem, p_tipo, left(p_mensagem, 3000)) returning id into i;
  return jsonb_build_object('ok', true, 'id', i);
end $$;

create or replace function public.meus_chamados() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'tipo', tipo, 'mensagem', mensagem, 'status', status, 'resposta', resposta,
         'criado_em', criado_em, 'atualizado_em', atualizado_em) order by criado_em desc), '[]'::jsonb)
  from public.chamados where user_id = auth.uid()
$$;

-- ---------- notificações ----------
create or replace function public.push_chave_publica() returns text
language sql stable security definer set search_path = public as $$
  select valor from public.config where chave = 'vapid_publica'
$$;

create or replace function public.push_inscrever(p_endpoint text, p_p256dh text, p_auth text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('erro','login'); end if;
  if p_endpoint !~ '^https://' then return jsonb_build_object('erro','endpoint'); end if;
  insert into public.push_inscricoes(user_id, endpoint, p256dh, auth) values (auth.uid(), p_endpoint, p_p256dh, p_auth)
    on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.push_cancelar(p_endpoint text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  delete from public.push_inscricoes where endpoint = p_endpoint and user_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.ping() returns text language sql stable set search_path = public as $$ select 'ok' $$;

-- ---------- painel (chave de administrador) ----------
create or replace function public.admin_linha(g public.garagens) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object(
    'id', g.id, 'cliente', coalesce(g.cliente, (select u.email from public.membros m join auth.users u on u.id = m.user_id where m.garagem_id = g.id and m.papel = 'dono' limit 1)),
    'contato', coalesce(g.contato, (select u.email from public.membros m join auth.users u on u.id = m.user_id where m.garagem_id = g.id and m.papel = 'dono' limit 1)),
    'situacao', g.situacao, 'obs', g.obs,
    'criado_em', g.criado_em, 'atualizado_em', g.atualizado_em,
    'membros', (select count(*) from public.membros m where m.garagem_id = g.id),
    'carro', jsonb_build_object('nome', g.dados->'v'->>'nome', 'modelo', g.dados->'v'->>'modelo', 'placa', g.dados->'v'->>'placa'),
    'n_a', coalesce(jsonb_array_length(case when jsonb_typeof(g.dados->'a')='array' then g.dados->'a' end),0),
    'n_g', coalesce(jsonb_array_length(case when jsonb_typeof(g.dados->'g')='array' then g.dados->'g' end),0),
    'total', round((
       coalesce((select sum(nullif(x->>'total','')::numeric) from jsonb_array_elements(case when jsonb_typeof(g.dados->'a')='array' then g.dados->'a' else '[]' end) x),0)
     + coalesce((select sum(nullif(x->>'valor','')::numeric) from jsonb_array_elements(case when jsonb_typeof(g.dados->'g')='array' then g.dados->'g' else '[]' end) x),0))::numeric, 2),
    'km', greatest(
       coalesce((select max(nullif(x->>'km','')::numeric) from jsonb_array_elements(case when jsonb_typeof(g.dados->'a')='array' then g.dados->'a' else '[]' end) x),0),
       coalesce((select max(nullif(x->>'km','')::numeric) from jsonb_array_elements(case when jsonb_typeof(g.dados->'g')='array' then g.dados->'g' else '[]' end) x),0))
  )
$$;

create or replace function public.admin_contas(p_chave text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', u.id, 'email', u.email, 'criado_em', u.created_at, 'ultimo_login', u.last_sign_in_at,
      'status', coalesce(s.status,'teste'), 'teste_ate', s.teste_ate, 'periodo_fim', s.periodo_fim, 'ativa', public.conta_ativa(u.id),
      'carros', (select count(*) from public.membros m where m.user_id = u.id)) order by u.created_at desc)
    from auth.users u left join public.assinaturas s on s.user_id = u.id), '[]'::jsonb);
end $$;

create or replace function public.admin_chamados(p_chave text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'email', c.email, 'tipo', c.tipo, 'mensagem', c.mensagem, 'status', c.status,
      'resposta', c.resposta, 'criado_em', c.criado_em, 'atualizado_em', c.atualizado_em,
      'carro', (select coalesce(g.dados->'v'->>'nome', g.dados->'v'->>'modelo') from public.garagens g where g.id = c.garagem_id))
      order by (c.status = 'resolvido'), c.criado_em desc) from public.chamados c), '[]'::jsonb);
end $$;

create or replace function public.admin_chamado_responder(p_chave text, p_id bigint, p_status text, p_resposta text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  if p_status not in ('aberto','andamento','resolvido') then return jsonb_build_object('erro','status'); end if;
  update public.chamados set status = p_status, resposta = nullif(left(p_resposta,3000),''), atualizado_em = now() where id = p_id;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.admin_resumo(p_chave text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins; meses text[] := array['Jan','Fev','Mar','Abr','Mai','Jun','Jul','Ago','Set','Out','Nov','Dez']; r jsonb;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  select jsonb_build_object(
    'clientes', (select count(*) from public.garagens),
    'ativos_30d', (select count(*) from public.garagens where atualizado_em > now() - interval '30 days'),
    'novos_mes', (select count(*) from public.garagens where criado_em >= date_trunc('month', now())),
    'registros', (select coalesce(sum(coalesce(jsonb_array_length(case when jsonb_typeof(dados->'a')='array' then dados->'a' end),0)
                                   + coalesce(jsonb_array_length(case when jsonb_typeof(dados->'g')='array' then dados->'g' end),0)),0) from public.garagens),
    'contas', (select count(*) from auth.users),
    'assinantes', (select count(*) from public.assinaturas where status = 'ativa'),
    'em_teste', (select count(*) from public.assinaturas where status = 'teste' and teste_ate > now()),
    'chamados_abertos', (select count(*) from public.chamados where status <> 'resolvido'),
    'por_mes', (select jsonb_agg(jsonb_build_object('mes', meses[extract(month from m)::int] || '/' || extract(year from m)::int,
                                                    'n', (select count(*) from public.garagens where date_trunc('month', criado_em) = m)) order by m)
                from generate_series(date_trunc('month', now()) - interval '5 months', date_trunc('month', now()), interval '1 month') m)
  ) into r;
  return jsonb_build_object('nome', a.nome, 'resumo', r,
    'admins', (select coalesce(jsonb_agg(jsonb_build_object('nome', nome, 'ultimo_acesso', ultimo_acesso) order by nome), '[]') from public.admins));
end $$;

create or replace function public.admin_novo_codigo(p_chave text, p_id bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins; c text;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  c := public.carro_gerar_codigo();
  update public.garagens set codigo = c, codigo_hash = public.carro_hash(c) where id = p_id;
  if not found then return jsonb_build_object('ok',false); end if;
  return jsonb_build_object('ok',true,'codigo',c);
end $$;

-- ---------- permissões ----------
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.ping(), public.historico_ver(text), public.push_chave_publica(),
  public.admin_resumo(text), public.admin_clientes(text), public.admin_cliente(text, bigint),
  public.admin_salvar(text, bigint, text, text, text, text), public.admin_novo_codigo(text, bigint),
  public.admin_excluir(text, bigint), public.admin_backup(text), public.admin_contas(text),
  public.admin_chamados(text), public.admin_chamado_responder(text, bigint, text, text) to anon, authenticated;
grant execute on function public.minha_conta(), public.carro_criar(jsonb), public.carro_entrar(text), public.carro_dados(bigint),
  public.carro_salvar(bigint, jsonb, integer), public.carro_membros(bigint), public.carro_remover_membro(bigint, uuid),
  public.carro_sair(bigint), public.carro_novo_codigo(bigint), public.carro_vendido(bigint),
  public.historico_criar(bigint, jsonb), public.historico_listar(bigint), public.historico_desativar(text),
  public.chamado_abrir(text, text, bigint), public.meus_chamados(), public.push_inscrever(text, text, text),
  public.push_cancelar(text) to authenticated;

select 'ok v2' as resultado;
