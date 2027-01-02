-- 09: reforço de segurança (limites de tentativas e de uso, permissões).
-- tabelas novas não devem ter permissão para o público (o RLS já bloqueava; isto fecha a porta de vez)
revoke all on public.preferencias, public.avisos_limpeza from anon, authenticated;

-- limite de tentativas ao digitar código de carro: 10 erros por hora por conta
create table if not exists public.tentativas_codigo (
  id bigserial primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  em timestamptz not null default now()
);
create index if not exists tentativas_codigo_user_em on public.tentativas_codigo(user_id, em);
alter table public.tentativas_codigo enable row level security;
revoke all on public.tentativas_codigo from anon, authenticated;
grant select, insert, delete on public.tentativas_codigo to service_role;

create or replace function public.carro_entrar(p_codigo text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare u uuid := auth.uid(); g public.garagens; tem_dono boolean; p text;
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  if (select count(*) from public.tentativas_codigo where user_id = u and em > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('erro','tentativas');
  end if;
  perform public.minha_conta();
  select * into g from public.garagens where codigo_hash = public.carro_hash(left(coalesce(p_codigo,''), 40));
  if not found then
    insert into public.tentativas_codigo(user_id) values (u);
    delete from public.tentativas_codigo where em < now() - interval '1 day';
    return jsonb_build_object('erro','codigo');
  end if;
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

-- link público do histórico: no máximo 20 ativos por carro
create or replace function public.historico_criar(p_id bigint, p_opcoes jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare t text := public.novo_token();
begin
  if public.eu_papel(p_id) is null then return jsonb_build_object('erro','acesso'); end if;
  if (select count(*) from public.compartilhamentos where garagem_id = p_id and ativo) >= 20 then return jsonb_build_object('erro','limite'); end if;
  if p_opcoes is null or jsonb_typeof(p_opcoes) <> 'object' or pg_column_size(p_opcoes) > 1000 then p_opcoes := '{}'::jsonb; end if;
  insert into public.compartilhamentos(token, garagem_id, criado_por, opcoes) values (t, p_id, auth.uid(), p_opcoes);
  return jsonb_build_object('ok', true, 'token', t);
end $$;

-- notificações: só endereços dos serviços oficiais de push e no máximo 10 aparelhos por conta
create or replace function public.push_inscrever(p_endpoint text, p_p256dh text, p_auth text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('erro','login'); end if;
  if length(coalesce(p_endpoint,'')) > 1000 or length(coalesce(p_p256dh,'')) > 200 or length(coalesce(p_auth,'')) > 100
     or p_endpoint !~ '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9.-]+\.notify\.windows\.com|[a-z0-9.-]+\.push\.apple\.com)/' then
    return jsonb_build_object('erro','endpoint');
  end if;
  if (select count(*) from public.push_inscricoes where user_id = auth.uid() and endpoint <> p_endpoint) >= 10 then
    delete from public.push_inscricoes where id = (select id from public.push_inscricoes where user_id = auth.uid() order by id limit 1);
  end if;
  insert into public.push_inscricoes(user_id, endpoint, p256dh, auth) values (auth.uid(), p_endpoint, p_p256dh, p_auth)
    on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
  return jsonb_build_object('ok', true);
end $$;

select 'ok seguranca' as resultado;
