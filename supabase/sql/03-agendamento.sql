-- Envio diário dos lembretes (9h07 de Brasília) e criação das chaves de notificação.
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;
select cron.unschedule(jobid) from cron.job where jobname = 'lembretes-diarios';
select cron.schedule('lembretes-diarios', '7 12 * * *', $job$
  select net.http_post(
    url := 'https://fgqpcbmrsqiuhnesnqnv.supabase.co/functions/v1/lembretes',
    headers := jsonb_build_object('Content-Type','application/json','x-segredo',(select valor from public.config where chave='cron_segredo')),
    body := '{}'::jsonb, timeout_milliseconds := 30000)
$job$);
-- rodar uma vez para criar as chaves de notificação:
select net.http_post(url := 'https://fgqpcbmrsqiuhnesnqnv.supabase.co/functions/v1/lembretes',
  headers := jsonb_build_object('Content-Type','application/json','x-segredo',(select valor from public.config where chave='cron_segredo')),
  body := '{"acao":"setup"}'::jsonb, timeout_milliseconds := 30000);
