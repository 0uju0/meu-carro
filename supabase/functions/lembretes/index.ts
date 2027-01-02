// Tanque Cheio: 4 vezes por dia (8h, 12h, 16h e 20h de Brasília) confere os lembretes de manutenção e manda notificação para o celular de quem tem acesso ao carro.
// Publicar com "Verify JWT" DESLIGADO. Só aceita chamadas com o cabeçalho x-segredo igual a config.cron_segredo.
// Na primeira execução cria as chaves de notificação (VAPID) e guarda na tabela config.
import { createClient } from 'npm:@supabase/supabase-js@2';
const chaveServico = () => { try { const o = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}'); const k = o.default || Object.values(o)[0]; if (k) return k as string; } catch { /* sem chaves novas */ } return Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || ''; };
import webpush from 'npm:web-push@3.6.7';

const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });
const num = (n: number) => Math.round(n).toLocaleString('pt-BR');

function mesesEntre(a: string, b: string) {
  return (+b.slice(0, 4) - +a.slice(0, 4)) * 12 + (+b.slice(5, 7) - +a.slice(5, 7)) + (+b.slice(8, 10) - +a.slice(8, 10)) / 30;
}
function diasAte(v: string, hoje: string) {
  const u = (x: string) => Date.UTC(+x.slice(0, 4), +x.slice(5, 7) - 1, +x.slice(8, 10));
  return Math.round((u(v) - u(hoje)) / 864e5);
}
const fdata = (v: string) => v.slice(8, 10) + '/' + v.slice(5, 7) + '/' + v.slice(0, 4);
function semana(d = new Date()) {
  const t = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()));
  t.setUTCDate(t.getUTCDate() + 4 - (t.getUTCDay() || 7));
  const ini = new Date(Date.UTC(t.getUTCFullYear(), 0, 1));
  return t.getUTCFullYear() + '-' + Math.ceil(((t.getTime() - ini.getTime()) / 864e5 + 1) / 7);
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, chaveServico(), { auth: { persistSession: false } });
  const body = await req.json().catch(() => ({}));
  const { data: cfgRows } = await admin.from('config').select('chave,valor');
  const cfg = Object.fromEntries((cfgRows ?? []).map((r: any) => [r.chave, r.valor]));
  // notificação de teste, pedida pelo próprio usuário no app
  let testeUser: string | null = null;
  if (body.acao === 'teste') {
    const token = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    const { data: { user } } = await admin.auth.getUser(token);
    if (!user) return json({ erro: 'login' }, 401);
    testeUser = user.id;
  } else if (!cfg.cron_segredo || req.headers.get('x-segredo') !== cfg.cron_segredo) return json({ erro: 'segredo' }, 401);

  if (!cfg.vapid_publica || !cfg.vapid_privada) {
    const k = webpush.generateVAPIDKeys();
    await admin.from('config').upsert([{ chave: 'vapid_publica', valor: k.publicKey }, { chave: 'vapid_privada', valor: k.privateKey }]);
    cfg.vapid_publica = k.publicKey; cfg.vapid_privada = k.privateKey;
  }
  webpush.setVapidDetails('mailto:' + (cfg.contato_email || 'contato@tanquecheio.app'), cfg.vapid_publica, cfg.vapid_privada);
  if (body.acao === 'setup') return json({ ok: true, vapid: true });

  if (body.acao === 'limpeza') {
    // LGPD: avisa 30 dias antes e apaga contas sem acesso há 12 meses. E-mail só se SMTP_USER e SMTP_PASS estiverem nos Secrets.
    const user = Deno.env.get('SMTP_USER'), pass = Deno.env.get('SMTP_PASS');
    let mailer: any = null;
    if (user && pass) {
      const nodemailer = (await import('npm:nodemailer@6.9.16')).default;
      mailer = nodemailer.createTransport({ host: Deno.env.get('SMTP_HOST') || 'smtp.gmail.com', port: 465, secure: true, auth: { user, pass } });
    }
    const { data: lista } = await admin.rpc('contas_para_avisar');
    let avisados = 0, emails = 0;
    for (const c of (lista ?? []) as any[]) {
      const quando = new Date(c.apagar_em).toLocaleDateString('pt-BR', { timeZone: 'America/Sao_Paulo' });
      if (mailer && c.email) {
        try {
          await mailer.sendMail({ from: `Tanque Cheio <${user}>`, to: c.email, subject: 'Seus dados no Tanque Cheio serão apagados em 30 dias',
            html: `<div style="font-family:Arial,sans-serif;max-width:480px;margin:0 auto;padding:24px;color:#1b2b36"><h2 style="color:#0f3b55">Tanque Cheio</h2><p>Sua conta está sem assinatura há quase 1 ano. Como prometemos na nossa Política de Privacidade, a conta e os dados dos seus carros serão <b>apagados em ${quando}</b>.</p><p>Se quiser manter, basta entrar no app e assinar de novo, ou baixar seus dados em Mais › Conta.</p><p><a href="https://0uju0.github.io/meu-carro/" style="background:#ff5a1f;color:#fff;text-decoration:none;padding:12px 22px;border-radius:8px;font-weight:bold">Abrir o Tanque Cheio</a></p><p style="font-size:12px;color:#6b7c88">Se não quiser manter, não precisa fazer nada.</p></div>` });
          emails++;
        } catch (_) { /* tenta de novo amanhã */ continue; }
      }
      const { data: meus } = await admin.from('push_inscricoes').select('endpoint,p256dh,auth').eq('user_id', c.user_id);
      for (const s of meus ?? []) {
        try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ titulo: 'Tanque Cheio', corpo: `Sua conta sem assinatura será apagada em ${quando}. Assine para manter seus dados.`, tag: 'limpeza', url: './#mais' }), { TTL: 86400 }); } catch (_) { /* ignora */ }
      }
      await admin.from('avisos_limpeza').upsert({ user_id: c.user_id, avisado_em: new Date().toISOString() });
      avisados++;
    }
    const { data: apagados } = await admin.rpc('limpeza_inativos');
    return json({ ok: true, avisados, emails, apagados: apagados ?? 0 });
  }

  if (testeUser) {
    const { data: meus } = await admin.from('push_inscricoes').select('id,endpoint,p256dh,auth').eq('user_id', testeUser);
    let n = 0;
    for (const s of meus ?? []) {
      try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ titulo: 'Tanque Cheio', corpo: 'Notificação de teste: os lembretes vão chegar assim.', tag: 'teste', url: './#mais' }), { TTL: 600 }); n++; }
      catch (e: any) { if (e?.statusCode === 404 || e?.statusCode === 410) await admin.from('push_inscricoes').delete().eq('id', s.id); }
    }
    return json({ ok: true, enviados: n });
  }
  const { data: subs } = await admin.from('push_inscricoes').select('id,user_id,endpoint,p256dh,auth');
  if (!subs?.length) return json({ ok: true, enviados: 0 });
  const porUser = new Map<string, any[]>();
  subs.forEach((s: any) => porUser.set(s.user_id, [...(porUser.get(s.user_id) ?? []), s]));

  const { data: membros } = await admin.from('membros').select('garagem_id,user_id,garagens(dados)').in('user_id', [...porUser.keys()]);
  const hoje = new Date().toISOString().slice(0, 10), sem = semana();
  // preferências de cada pessoa (padrão: 90% do prazo, 30 dias antes, às 8h). Hora atual em Brasília (UTC-3).
  const horaAgora = (new Date().getUTCHours() + 21) % 24;
  const { data: prefRows } = await admin.from('preferencias').select('user_id,aviso_pct,aviso_dias,aviso_hora').in('user_id', [...porUser.keys()]);
  const prefs = new Map<string, { pct: number; dias: number; hora: number }>();
  (prefRows ?? []).forEach((r: any) => prefs.set(r.user_id, { pct: r.aviso_pct, dias: r.aviso_dias, hora: r.aviso_hora }));
  let enviados = 0, removidos = 0;
  const liberado = new Map<number, boolean>();

  for (const m of membros ?? []) {
    const pf = prefs.get(m.user_id) ?? { pct: 90, dias: 30, hora: 8 };
    if (!body.ignorar_hora && horaAgora < pf.hora) continue; // ainda não chegou o horário escolhido; avisa na próxima conferência
    if (!liberado.has(m.garagem_id)) {
      const { data } = await admin.rpc('carro_liberado', { p_garagem: m.garagem_id });
      liberado.set(m.garagem_id, !!data);
    }
    if (!liberado.get(m.garagem_id)) continue;
    const d: any = (m as any).garagens?.dados ?? {};
    const a = Array.isArray(d.a) ? d.a : [], g = Array.isArray(d.g) ? d.g : [], l = Array.isArray(d.l) ? d.l : [];
    const km = Math.max(0, ...a.map((x: any) => +x.km || 0), ...g.map((x: any) => +x.km || 0), ...l.map((x: any) => +x.uKm || 0));
    const carro = d.v?.nome || d.v?.modelo || 'Seu carro';
    const envia = async (chave: string, titulo: string, corpo: string, tag: string) => {
      const { error: dup } = await admin.from('avisos_enviados').insert({ chave });
      if (dup) return; // já avisado
      const msg = JSON.stringify({ titulo, corpo, tag, url: './#manutencao' });
      for (const s of porUser.get(m.user_id) ?? []) {
        try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, msg, { TTL: 86400 }); enviados++; }
        catch (e: any) { if (e?.statusCode === 404 || e?.statusCode === 410) { await admin.from('push_inscricoes').delete().eq('id', s.id); removidos++; } }
      }
    };
    for (const x of l) {
      if (x.venc && /^\d{4}-\d{2}-\d{2}$/.test(x.venc)) {
        // vencimentos por data (IPVA, licenciamento, seguro, CNH): avisa com a antecedência escolhida (padrão 30 dias), 7 dias antes, no dia e depois 1 vez por semana
        const d = diasAte(x.venc, hoje);
        const etapa = d < 0 ? 'atr' + sem : d === 0 ? 'hoje' : d <= Math.min(7, pf.dias) ? '7' : d <= pf.dias ? 'antes' : '';
        if (!etapa) continue;
        const corpo = d < 0 ? `Venceu em ${fdata(x.venc)}. Regularize para evitar multa.` : d === 0 ? 'Vence hoje.' : `Vence em ${d} dia${d === 1 ? '' : 's'} (${fdata(x.venc)}).`;
        await envia(`${m.garagem_id}|${x.id}|${m.user_id}|${x.venc}|${etapa}`, `${carro}: ${x.nome}`, corpo, `v-${m.garagem_id}-${x.id}`);
        continue;
      }
      let p = -1; const txt: string[] = [];
      if (x.km && x.uKm != null && x.uKm !== '') { const rest = +x.uKm + +x.km - km; p = Math.max(p, (km - x.uKm) / x.km); txt.push(rest >= 0 ? `faltam ${num(rest)} km` : `passou ${num(-rest)} km`); }
      if (x.meses && x.uData) { const mm = mesesEntre(x.uData, hoje); p = Math.max(p, mm / x.meses); const rest = x.meses - mm; txt.push(rest >= 0 ? `faltam ${num(rest)} meses` : `passou ${num(-rest)} meses`); }
      if (p < pf.pct / 100) continue;
      await envia(`${m.garagem_id}|${x.id}|${m.user_id}|${sem}`, `${carro}: ${x.nome}`, (p >= 1 ? 'Está na hora: ' : 'Está chegando: ') + txt.join(' · '), `l-${m.garagem_id}-${x.id}`);
    }
  }
  await admin.from('avisos_enviados').delete().lt('enviado_em', new Date(Date.now() - 400 * 864e5).toISOString());
  return json({ ok: true, enviados, removidos });
});
