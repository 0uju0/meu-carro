-- 06: lembretes 4x por dia, vencimentos (IPVA, licenciamento, seguro, CNH) fora do histórico público.
select cron.unschedule(jobid) from cron.job where jobname = 'lembretes-diarios';
select cron.schedule('lembretes-diarios', '7 11,15,19,23 * * *', $job$
  select net.http_post(
    url := 'https://fgqpcbmrsqiuhnesnqnv.supabase.co/functions/v1/lembretes',
    headers := jsonb_build_object('Content-Type','application/json','x-segredo',(select valor from public.config where chave='cron_segredo')),
    body := '{}'::jsonb, timeout_milliseconds := 30000)
$job$);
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
    'l', coalesce((select jsonb_agg(x) from jsonb_array_elements(case when jsonb_typeof(d->'l')='array' then d->'l' else '[]' end) x where not (x ? 'venc')), '[]'),
    'opcoes', o, 'gerado_em', s.criado_em, 'consultado_em', now());
end $$;
