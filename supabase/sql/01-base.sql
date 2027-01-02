-- Tanque Cheio: banco do app (mesmo contrato de RPCs do app "Meu carro")
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.garagens(
  id bigint generated always as identity primary key,
  codigo_hash text not null unique,
  dados jsonb not null default '{}'::jsonb,
  versao integer not null default 1,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  cliente text,
  contato text,
  situacao text not null default 'teste' check (situacao in ('teste','ativo','pausado','cancelado')),
  obs text
);
create table if not exists public.admins(
  id bigint generated always as identity primary key,
  nome text not null unique,
  chave_hash text not null unique,
  ultimo_acesso timestamptz,
  criado_em timestamptz not null default now()
);
alter table public.garagens enable row level security;
alter table public.admins enable row level security;
revoke all on public.garagens, public.admins from anon, authenticated;

-- ---------- funções internas ----------
create or replace function public.carro_hash(p text) returns text
language sql immutable set search_path = public as $$
  select encode(sha256(convert_to(regexp_replace(upper(coalesce(p,'')),'[^A-Z0-9]','','g'),'UTF8')),'hex')
$$;

create or replace function public.carro_gerar_codigo() returns text
language plpgsql volatile set search_path = public, extensions as $$
declare alfa text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; b bytea := extensions.gen_random_bytes(16); s text := ''; i int;
begin
  for i in 0..15 loop
    s := s || substr(alfa, 1 + (get_byte(b,i) % 32), 1);
    if i in (3,7,11) then s := s || '-'; end if;
  end loop;
  return s;
end $$;

create or replace function public.admin_quem(p_chave text) returns public.admins
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  if p_chave is null or length(p_chave) < 10 then return null; end if;
  update public.admins set ultimo_acesso = now()
   where chave_hash = encode(sha256(convert_to(p_chave,'UTF8')),'hex') returning * into a;
  return a;
end $$;

create or replace function public.admin_linha(g public.garagens) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object(
    'id', g.id, 'cliente', g.cliente, 'contato', g.contato, 'situacao', g.situacao, 'obs', g.obs,
    'criado_em', g.criado_em, 'atualizado_em', g.atualizado_em,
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

create or replace function public.admin_criar(p_nome text) returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare k text := 'ADM-' || replace(public.carro_gerar_codigo(),'-','') || replace(public.carro_gerar_codigo(),'-','');
begin
  insert into public.admins(nome, chave_hash) values (p_nome, encode(sha256(convert_to(k,'UTF8')),'hex'));
  return k;
end $$;

-- ---------- RPCs do app ----------
create or replace function public.carro_novo(p_dados jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare c text; tentativas int := 0;
begin
  if p_dados is null or jsonb_typeof(p_dados) <> 'object' then p_dados := '{}'::jsonb; end if;
  if pg_column_size(p_dados) > 2000000 then return jsonb_build_object('ok',false,'erro','tamanho'); end if;
  loop
    c := public.carro_gerar_codigo();
    begin
      insert into public.garagens(codigo_hash, dados) values (public.carro_hash(c), p_dados);
      exit;
    exception when unique_violation then
      tentativas := tentativas + 1; if tentativas > 5 then raise; end if;
    end;
  end loop;
  return jsonb_build_object('ok', true, 'codigo', c, 'versao', 1);
end $$;

create or replace function public.carro_ler(p_codigo text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g public.garagens;
begin
  select * into g from public.garagens where codigo_hash = public.carro_hash(p_codigo);
  if not found then return jsonb_build_object('ok',false,'erro','codigo'); end if;
  return jsonb_build_object('ok',true,'versao',g.versao,'dados',g.dados);
end $$;

create or replace function public.carro_salvar(p_codigo text, p_dados jsonb, p_versao integer) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare g public.garagens;
begin
  if p_dados is null or jsonb_typeof(p_dados) <> 'object' then return jsonb_build_object('ok',false,'erro','dados'); end if;
  if pg_column_size(p_dados) > 2000000 then return jsonb_build_object('ok',false,'erro','tamanho'); end if;
  select * into g from public.garagens where codigo_hash = public.carro_hash(p_codigo) for update;
  if not found then return jsonb_build_object('ok',false,'erro','codigo'); end if;
  if g.versao <> coalesce(p_versao,-1) then
    return jsonb_build_object('ok',false,'erro','versao','versao',g.versao,'dados',g.dados);
  end if;
  update public.garagens set dados = p_dados, versao = versao + 1, atualizado_em = now() where id = g.id;
  return jsonb_build_object('ok',true,'versao',g.versao + 1);
end $$;

-- ---------- RPCs do painel (todas exigem chave) ----------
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
    'por_mes', (select jsonb_agg(jsonb_build_object('mes', meses[extract(month from m)::int] || '/' || extract(year from m)::int,
                                                    'n', (select count(*) from public.garagens where date_trunc('month', criado_em) = m)) order by m)
                from generate_series(date_trunc('month', now()) - interval '5 months', date_trunc('month', now()), interval '1 month') m)
  ) into r;
  return jsonb_build_object('nome', a.nome, 'resumo', r,
    'admins', (select coalesce(jsonb_agg(jsonb_build_object('nome', nome, 'ultimo_acesso', ultimo_acesso) order by nome), '[]') from public.admins));
end $$;

create or replace function public.admin_clientes(p_chave text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  return (select coalesce(jsonb_agg(public.admin_linha(g) order by g.atualizado_em desc), '[]') from public.garagens g);
end $$;

create or replace function public.admin_cliente(p_chave text, p_id bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins; d jsonb;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  select dados into d from public.garagens where id = p_id;
  return jsonb_build_object('dados', d);
end $$;

create or replace function public.admin_salvar(p_chave text, p_id bigint, p_cliente text, p_contato text, p_situacao text, p_obs text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  if p_situacao not in ('teste','ativo','pausado','cancelado') then return jsonb_build_object('ok',false,'erro','situacao'); end if;
  update public.garagens set cliente = nullif(left(p_cliente,80),''), contato = nullif(left(p_contato,80),''),
         situacao = p_situacao, obs = nullif(left(p_obs,500),'') where id = p_id;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.admin_novo_codigo(p_chave text, p_id bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins; c text;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  c := public.carro_gerar_codigo();
  update public.garagens set codigo_hash = public.carro_hash(c) where id = p_id;
  if not found then return jsonb_build_object('ok',false); end if;
  return jsonb_build_object('ok',true,'codigo',c);
end $$;

create or replace function public.admin_excluir(p_chave text, p_id bigint) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  delete from public.garagens where id = p_id;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.admin_backup(p_chave text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a public.admins;
begin
  a := public.admin_quem(p_chave); if a.id is null then return jsonb_build_object('erro','chave'); end if;
  return jsonb_build_object('app','tanque-cheio','exportado', now(),
    'clientes', (select coalesce(jsonb_agg(public.admin_linha(g) || jsonb_build_object('dados', g.dados) order by g.id), '[]') from public.garagens g));
end $$;

-- ---------- permissões ----------
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.carro_novo(jsonb), public.carro_ler(text), public.carro_salvar(text, jsonb, integer),
  public.admin_resumo(text), public.admin_clientes(text), public.admin_cliente(text, bigint),
  public.admin_salvar(text, bigint, text, text, text, text), public.admin_novo_codigo(text, bigint),
  public.admin_excluir(text, bigint), public.admin_backup(text) to anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

select 'ok' as resultado;
