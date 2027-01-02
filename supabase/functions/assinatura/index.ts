// Tanque Cheio: abre o pagamento da mensalidade (Stripe Checkout) ou o portal para trocar cartão/cancelar.
// Segredos necessários (Edge Functions > Secrets): STRIPE_SECRET_KEY e STRIPE_PRICE_ID.
import { createClient } from 'npm:@supabase/supabase-js@2';
const chaveServico = () => { try { const o = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}'); const k = o.default || Object.values(o)[0]; if (k) return k as string; } catch { /* sem chaves novas */ } return Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || ''; };

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });
const APP = 'https://0uju0.github.io/meu-carro/';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  const KEY = Deno.env.get('STRIPE_SECRET_KEY'), PRICE = Deno.env.get('STRIPE_PRICE_ID');
  if (!KEY || !PRICE) return json({ erro: 'pagamento_nao_configurado' }, 503);
  const service = chaveServico();
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, chaveServico(), { auth: { persistSession: false } });

  const token = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
  const { data: { user } } = await admin.auth.getUser(token);
  if (!user) return json({ erro: 'login' }, 401);

  const body = await req.json().catch(() => ({}));
  const acao = body.acao === 'portal' ? 'portal' : 'checkout';
  const volta = typeof body.volta === 'string' && body.volta.startsWith(APP) ? body.volta : APP;

  const stripe = async (path: string, params: Record<string, string>) => {
    const r = await fetch('https://api.stripe.com/v1/' + path, {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + KEY, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(params),
    });
    return await r.json();
  };

  let { data: a } = await admin.from('assinaturas').select('*').eq('user_id', user.id).maybeSingle();
  if (!a) { await admin.from('assinaturas').insert({ user_id: user.id }); a = { user_id: user.id }; }

  let cliente = a.stripe_cliente as string | null;
  if (!cliente) {
    const c = await stripe('customers', { email: user.email ?? '', 'metadata[user_id]': user.id });
    if (c.error) return json({ erro: c.error.message }, 502);
    cliente = c.id;
    await admin.from('assinaturas').update({ stripe_cliente: cliente }).eq('user_id', user.id);
  }

  if (acao === 'portal') {
    const s = await stripe('billing_portal/sessions', { customer: cliente!, return_url: volta + '#mais' });
    return s.url ? json({ url: s.url }) : json({ erro: s.error?.message ?? 'portal' }, 502);
  }

  const s = await stripe('checkout/sessions', {
    mode: 'subscription',
    customer: cliente!,
    'line_items[0][price]': PRICE,
    'line_items[0][quantity]': '1',
    success_url: volta + '?assinatura=ok',
    cancel_url: volta + '#mais',
    client_reference_id: user.id,
    'subscription_data[metadata][user_id]': user.id,
    locale: 'pt-BR',
    allow_promotion_codes: 'true',
  });
  return s.url ? json({ url: s.url }) : json({ erro: s.error?.message ?? 'checkout' }, 502);
});
