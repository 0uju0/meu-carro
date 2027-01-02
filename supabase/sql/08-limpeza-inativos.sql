-- 08: limpeza automática (LGPD). Quem está sem acesso há 12 meses tem a conta e os dados apagados.
-- 30 dias antes recebe aviso por e-mail (e no celular, se tiver notificação ligada). Roda 1 vez por dia.
create table if not exists public.avisos_limpeza (
  user_id uuid primary key references auth.users(id) on delete cascade,
  avisado_em timestamptz not null default now()
);
alter table public.avisos_limpeza enable row level security;
grant select, insert, update, delete on public.avisos_limpeza to service_role;

-- quando o acesso terminou (null = ainda tem acesso ou nunca teve assinatura registrada)
create or replace function public.fim_acesso(p_user uuid) returns timestamptz
language sql stable security definer set search_path = public as $$
  select case when public.conta_ativa(p_user) then null
              else greatest(coalesce(a.periodo_fim, '-infinity'::timestamptz), coalesce(a.teste_ate, '-infinity'::timestamptz)) end
  from public.assinaturas a where a.user_id = p_user
$$;

-- apaga uma conta (mesma regra do "Excluir minha conta": carro com família passa para o próximo membro)
create or replace function public.apagar_usuario(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, auth as $$
declare r record; prox uuid;
begin
  for r in select garagem_id, papel from public.membros where user_id = p_user loop
    delete from public.membros where garagem_id = r.garagem_id and user_id = p_user;
    if not exists(select 1 from public.membros where garagem_id = r.garagem_id) then
      delete from public.garagens where id = r.garagem_id;
    elsif r.papel = 'dono' then
      select user_id into prox from public.membros where garagem_id = r.garagem_id order by criado_em limit 1;
      update public.membros set papel = 'dono' where garagem_id = r.garagem_id and user_id = prox;
    end if;
  end loop;
  update public.chamados set user_id = null, email = null where user_id = p_user;
  delete from public.push_inscricoes where user_id = p_user;
  delete from public.assinaturas where user_id = p_user;
  delete from auth.users where id = p_user;
end $$;

-- quem deve receber o aviso agora: sem acesso há 11 meses ou mais, ainda não avisado
create or replace function public.contas_para_avisar() returns table(user_id uuid, email text, apagar_em timestamptz)
language sql stable security definer set search_path = public, auth as $$
  select a.user_id, u.email, public.fim_acesso(a.user_id) + interval '365 days'
  from public.assinaturas a join auth.users u on u.id = a.user_id
  where not (a.stripe_assinatura is not null and a.status in ('ativa','atrasada'))
    and public.fim_acesso(a.user_id) < now() - interval '335 days'
    and not exists(select 1 from public.avisos_limpeza l where l.user_id = a.user_id and l.avisado_em > public.fim_acesso(a.user_id))
$$;

-- apaga quem está sem acesso há 12 meses e foi avisado há pelo menos 25 dias
create or replace function public.limpeza_inativos() returns int
language plpgsql volatile security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select a.user_id from public.assinaturas a
           where not (a.stripe_assinatura is not null and a.status in ('ativa','atrasada'))
             and public.fim_acesso(a.user_id) < now() - interval '365 days'
             and exists(select 1 from public.avisos_limpeza l where l.user_id = a.user_id
                        and l.avisado_em > public.fim_acesso(a.user_id) and l.avisado_em < now() - interval '25 days') loop
    perform public.apagar_usuario(r.user_id); n := n + 1;
  end loop;
  return n;
end $$;

revoke all on function public.fim_acesso(uuid), public.apagar_usuario(uuid), public.contas_para_avisar(), public.limpeza_inativos() from public, anon, authenticated;
grant execute on function public.fim_acesso(uuid), public.apagar_usuario(uuid), public.contas_para_avisar(), public.limpeza_inativos() to service_role;

-- 1 vez por dia, às 3h07 de Brasília
select cron.unschedule(jobid) from cron.job where jobname = 'limpeza-diaria';
select cron.schedule('limpeza-diaria', '7 6 * * *', $job$
  select net.http_post(
    url := 'https://fgqpcbmrsqiuhnesnqnv.supabase.co/functions/v1/lembretes',
    headers := jsonb_build_object('Content-Type','application/json','x-segredo',(select valor from public.config where chave='cron_segredo')),
    body := '{"acao":"limpeza"}'::jsonb, timeout_milliseconds := 30000)
$job$);

select 'ok limpeza' as resultado;
