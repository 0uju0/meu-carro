-- Tanque Cheio: LGPD (registro do aceite, exportação e exclusão da conta)
alter table public.assinaturas add column if not exists termos_versao text;
alter table public.assinaturas add column if not exists termos_aceitos_em timestamptz;

create or replace function public.aceitar_termos(p_versao text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('erro','login'); end if;
  insert into public.assinaturas(user_id, termos_versao, termos_aceitos_em) values (auth.uid(), left(p_versao,20), now())
    on conflict (user_id) do update set termos_versao = excluded.termos_versao, termos_aceitos_em = now()
    where public.assinaturas.termos_versao is distinct from excluded.termos_versao;
  return jsonb_build_object('ok', true);
end $$;

-- cópia de tudo o que o app guarda sobre a pessoa (direito de acesso e portabilidade)
create or replace function public.meus_dados() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare u uuid := auth.uid();
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  return jsonb_build_object(
    'app', 'tanque-cheio', 'gerado_em', now(),
    'conta', (select jsonb_build_object('email', email, 'criada_em', created_at, 'ultimo_login', last_sign_in_at) from auth.users where id = u),
    'assinatura', (select to_jsonb(a) - 'stripe_cliente' - 'stripe_assinatura' from public.assinaturas a where user_id = u),
    'carros', coalesce((select jsonb_agg(jsonb_build_object('papel', m.papel, 'desde', m.criado_em, 'dados', g.dados) order by m.criado_em)
                        from public.membros m join public.garagens g on g.id = m.garagem_id where m.user_id = u), '[]'::jsonb),
    'chamados', coalesce((select jsonb_agg(jsonb_build_object('tipo', tipo, 'mensagem', mensagem, 'status', status, 'resposta', resposta, 'criado_em', criado_em))
                          from public.chamados where user_id = u), '[]'::jsonb),
    'aparelhos_com_notificacao', (select count(*) from public.push_inscricoes where user_id = u));
end $$;

-- exclusão da conta: carros que só a pessoa acompanha são apagados; carros com família passam para o próximo membro
create or replace function public.excluir_conta() returns jsonb
language plpgsql volatile security definer set search_path = public, auth as $$
declare u uuid := auth.uid(); r record; prox uuid;
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  if exists(select 1 from public.assinaturas where user_id = u and stripe_assinatura is not null and status in ('ativa','atrasada')) then
    return jsonb_build_object('erro','assinatura_ativa');
  end if;
  for r in select garagem_id, papel from public.membros where user_id = u loop
    delete from public.membros where garagem_id = r.garagem_id and user_id = u;
    if not exists(select 1 from public.membros where garagem_id = r.garagem_id) then
      delete from public.garagens where id = r.garagem_id;
    elsif r.papel = 'dono' then
      select user_id into prox from public.membros where garagem_id = r.garagem_id order by criado_em limit 1;
      update public.membros set papel = 'dono' where garagem_id = r.garagem_id and user_id = prox;
    end if;
  end loop;
  update public.chamados set user_id = null, email = null where user_id = u;
  delete from public.push_inscricoes where user_id = u;
  delete from public.assinaturas where user_id = u;
  delete from auth.users where id = u;
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function public.aceitar_termos(text), public.meus_dados(), public.excluir_conta() from public, anon;
grant execute on function public.aceitar_termos(text), public.meus_dados(), public.excluir_conta() to authenticated;
select 'ok lgpd' as resultado;
