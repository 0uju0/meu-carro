// Tanque Cheio: recebe os avisos da Stripe e atualiza a assinatura de cada conta.
// Publicar com "Verify JWT" DESLIGADO. Segredos: STRIPE_SECRET_KEY e STRIPE_WEBHOOK_SECRET.
import { createClient } from 'npm:@supabase/supabase-js@2';
const chaveServico = () => { try { const o = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}'); const k = o.default || Object.values(o)[0]; if (k) return k as string; } catch { /* sem chaves novas */ } return Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || ''; };

const enc = new TextEncoder();
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join('');

async function assinaturaValida(payload: string, header: string, segredo: string) {
  const partes = Object.fromEntries(header.split(',').map((p) => p.split('=') as [string, string]).filter((p) => p.length === 2)) as Record<string, string>;
  const v1 = header.split(',').filter((p) => p.startsWith('v1=')).map((p) => p.slice(3));
  const t = partes.t;
  if (!t || !v1.length || Math.abs(Date.now() / 1000 - Number(t)) > 300) return false;
  const k = await crypto.subtle.importKey('raw', enc.encode(segredo), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const esperado = hex(await crypto.subtle.sign('HMAC', k, enc.encode(t + '.' + payload)));
  return v1.includes(esperado);
}

const situacao = (s: string) =>
  s === 'active' || s === 'trialing' ? 'ativa' : s === 'canceled' || s === 'incomplete_expired' ? 'cancelada' : 'atrasada';

Deno.serve(async (req) => {
  const segredo = Deno.env.get('STRIPE_WEBHOOK_SECRET'), KEY = Deno.env.get('STRIPE_SECRET_KEY');
  if (!segredo || !KEY) return new Response('nao configurado', { status: 503 });
  const payload = await req.text();
  if (!(await assinaturaValida(payload, req.headers.get('stripe-signature') || '', segredo))) return new Response('assinatura invalida', { status: 400 });

  const evt = JSON.parse(payload);
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, chaveServico(), { auth: { persistSession: false } });
  const getSub = async (id: string) => (await fetch('https://api.stripe.com/v1/subscriptions/' + id, { headers: { Authorization: 'Bearer ' + KEY } })).json();

  const salvar = async (sub: any, userHint?: string) => {
    let user = userHint || sub.metadata?.user_id;
    if (!user) {
      const { data } = await admin.from('assinaturas').select('user_id').eq('stripe_cliente', sub.customer).maybeSingle();
      user = data?.user_id;
    }
    if (!user) return;
    const fim = sub.current_period_end ?? sub.items?.data?.[0]?.current_period_end;
    const st = situacao(sub.status);
    await admin.from('assinaturas').upsert({
      user_id: user,
      status: st,
      periodo_fim: fim ? new Date(fim * 1000).toISOString() : null,
      stripe_cliente: sub.customer,
      stripe_assinatura: st === 'cancelada' ? null : sub.id,
      atualizado_em: new Date().toISOString(),
    }, { onConflict: 'user_id' });
  };

  const o = evt.data?.object ?? {};
  switch (evt.type) {
    case 'checkout.session.completed':
      if (o.mode === 'subscription' && o.subscription) await salvar(await getSub(o.subscription), o.client_reference_id);
      break;
    case 'customer.subscription.created':
    case 'customer.subscription.updated':
    case 'customer.subscription.deleted':
      await salvar(o);
      break;
    case 'invoice.payment_failed':
      if (o.customer) await admin.from('assinaturas').update({ status: 'atrasada', atualizado_em: new Date().toISOString() }).eq('stripe_cliente', o.customer);
      break;
    case 'invoice.paid':
      if (o.subscription) await salvar(await getSub(o.subscription));
      break;
  }
  return new Response(JSON.stringify({ recebido: true }), { headers: { 'Content-Type': 'application/json' } });
});
