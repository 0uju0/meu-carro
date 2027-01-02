-- 07: cada pessoa escolhe quando quer ser avisada (padrão: 90% do prazo, 30 dias antes dos vencimentos, às 8h).
create table if not exists public.preferencias (
  user_id uuid primary key references auth.users(id) on delete cascade,
  aviso_pct int not null default 90 check (aviso_pct between 50 and 100),
  aviso_dias int not null default 30 check (aviso_dias between 1 and 90),
  aviso_hora int not null default 8 check (aviso_hora in (8, 12, 16, 20)),
  atualizado_em timestamptz not null default now()
);
alter table public.preferencias enable row level security;
grant select, insert, update, delete on public.preferencias to service_role;

create or replace function public.prefs_ler() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare u uuid := auth.uid(); p public.preferencias;
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  select * into p from public.preferencias where user_id = u;
  return jsonb_build_object('ok', true, 'pct', coalesce(p.aviso_pct, 90), 'dias', coalesce(p.aviso_dias, 30), 'hora', coalesce(p.aviso_hora, 8));
end $$;

create or replace function public.prefs_salvar(p_pct int, p_dias int, p_hora int) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare u uuid := auth.uid();
begin
  if u is null then return jsonb_build_object('erro','login'); end if;
  if p_pct is null or p_pct < 50 or p_pct > 100 or p_dias is null or p_dias < 1 or p_dias > 90 or p_hora not in (8, 12, 16, 20) then
    return jsonb_build_object('erro','valor');
  end if;
  insert into public.preferencias(user_id, aviso_pct, aviso_dias, aviso_hora) values (u, p_pct, p_dias, p_hora)
  on conflict (user_id) do update set aviso_pct = excluded.aviso_pct, aviso_dias = excluded.aviso_dias, aviso_hora = excluded.aviso_hora, atualizado_em = now();
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.prefs_ler(), public.prefs_salvar(int, int, int) from public, anon;
grant execute on function public.prefs_ler(), public.prefs_salvar(int, int, int) to authenticated;

-- LGPD: as preferências entram no "Baixar meus dados"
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
    'preferencias_de_aviso', (select jsonb_build_object('pct', aviso_pct, 'dias', aviso_dias, 'hora', aviso_hora) from public.preferencias where user_id = u),
    'aparelhos_com_notificacao', (select count(*) from public.push_inscricoes where user_id = u));
end $$;

select 'ok preferencias' as resultado;
