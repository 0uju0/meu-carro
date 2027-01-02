// Teste de ponta a ponta do app com um "Supabase" falso em memória.
const { chromium } = require('playwright');
const fs = require('fs'), path = require('path');
const SRC = path.join(__dirname, '..'), OUT = path.join(__dirname, 'out');
fs.mkdirSync(OUT, { recursive: true });
const SB = fs.readFileSync(path.join(__dirname, 'sb.bundle.js'));
const LJS = fs.readFileSync(path.join(__dirname, 'node_modules/leaflet/') + 'dist/leaflet.js');
const LCSS = fs.readFileSync(path.join(__dirname, 'node_modules/leaflet/') + 'dist/leaflet.css');
const FONT = path.join(__dirname, 'node_modules/@fontsource/outfit/files');

// ---- backend falso ----
const DB = { carros: {}, membros: [], links: {}, chamados: [], ass: { status: 'teste', teste_ate: new Date(Date.now() + 6 * 864e5).toISOString(), periodo_fim: null, ativa: true, tem_cartao: false }, n: 1, push: [] };
const USER = { id: 'u1', email: 'jose@teste.dev' };
const cod = () => Array.from({ length: 4 }, () => Math.random().toString(36).slice(2, 6).toUpperCase().replace(/[01OI]/g, 'X').padEnd(4, 'Z')).join('-');
function rpc(fn, a) {
  const meu = id => DB.membros.find(m => m.g === id && m.u === USER.id);
  switch (fn) {
    case 'minha_conta': return { email: USER.email, assinatura: DB.ass, carros: DB.membros.filter(m => m.u === USER.id).map(m => { const c = DB.carros[m.g]; return { id: m.g, nome: c.dados.v && c.dados.v.nome, modelo: c.dados.v && c.dados.v.modelo, placa: c.dados.v && c.dados.v.placa, papel: m.p, versao: c.versao, liberado: true }; }) };
    case 'carro_criar': { const id = DB.n++, c = cod(); DB.carros[id] = { dados: a.p_dados, versao: 1, codigo: c }; DB.membros.push({ g: id, u: USER.id, p: 'dono', email: USER.email }); return { ok: true, id, codigo: c, versao: 1 }; }
    case 'carro_dados': { const m = meu(a.p_id); if (!m) return { erro: 'acesso' }; const c = DB.carros[a.p_id]; return { ok: true, versao: c.versao, dados: c.dados, papel: m.p, codigo: c.codigo }; }
    case 'carro_salvar': { const c = DB.carros[a.p_id]; if (c.versao !== a.p_versao) return { ok: false, erro: 'versao', versao: c.versao, dados: c.dados }; c.dados = a.p_dados; c.versao++; return { ok: true, versao: c.versao }; }
    case 'carro_membros': return DB.membros.filter(m => m.g === a.p_id).map(m => ({ user_id: m.u, email: m.email, papel: m.p, eu: m.u === USER.id, desde: new Date().toISOString() }));
    case 'historico_listar': return Object.entries(DB.links).filter(([, l]) => l.g === a.p_id && l.ativo).map(([t, l]) => ({ token: t, opcoes: l.o, acessos: l.n, criado_em: new Date().toISOString() }));
    case 'historico_criar': { const t = 'tok' + DB.n++; DB.links[t] = { g: a.p_id, o: a.p_opcoes, ativo: true, n: 0 }; return { ok: true, token: t }; }
    case 'historico_ver': { const l = DB.links[a.p_token]; if (!l || !l.ativo) return { erro: 'link' }; l.n++; const d = DB.carros[l.g].dados; return { ok: true, v: { ...d.v, placa: l.o.placa ? d.v.placa : null }, g: d.g, a: d.a, l: d.l, opcoes: l.o, consultado_em: new Date().toISOString() }; }
    case 'meus_chamados': return DB.chamados;
    case 'prefs_ler': return DB.prefs ? { ok: true, ...DB.prefs } : { ok: true, pct: 90, dias: 30, hora: 8 };
    case 'prefs_salvar': DB.prefs = { pct: a.p_pct, dias: a.p_dias, hora: a.p_hora }; return { ok: true };
    case 'chamado_abrir': DB.chamados.unshift({ id: DB.n++, tipo: a.p_tipo, mensagem: a.p_mensagem, status: 'aberto', resposta: null, criado_em: new Date().toISOString() }); return { ok: true };
    case 'carro_entrar': { const e = Object.entries(DB.carros).find(([, c]) => c.codigo === a.p_codigo); if (!e) return { erro: 'codigo' }; return { ok: true, id: +e[0], papel: 'dono' }; }
    case 'carro_vendido': { const c = DB.carros[a.p_id]; c.codigo = cod(); DB.membros = DB.membros.filter(m => m.g !== a.p_id); return { ok: true, codigo: c.codigo }; }
    case 'push_chave_publica': return null;
    default: return { erro: 'nao_mockado:' + fn };
  }
}
const SESSION = () => ({ access_token: 'h.' + Buffer.from(JSON.stringify({ sub: USER.id, exp: Math.floor(Date.now() / 1000) + 3600, email: USER.email, role: 'authenticated' })).toString('base64url') + '.s', token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, refresh_token: 'r1', user: { id: USER.id, email: USER.email, aud: 'authenticated', role: 'authenticated', app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() } });

async function setup(ctx, log) {
  await ctx.route(/fonts\.googleapis\.com/, r => r.fulfill({ contentType: 'text/css', body: [500, 600, 700, 800].map(w => `@font-face{font-family:Outfit;font-weight:${w};src:url(https://fonts.gstatic.com/o${w}.woff2)}`).join('') }));
  await ctx.route(/fonts\.gstatic\.com\/o(\d+)/, r => { const w = r.request().url().match(/o(\d+)\.woff2/)[1]; r.fulfill({ contentType: 'font/woff2', body: fs.readFileSync(`${FONT}/outfit-latin-${w}-normal.woff2`) }); });
  await ctx.route(/cdn\.jsdelivr\.net/, r => r.fulfill({ contentType: 'application/javascript', body: SB }));
  await ctx.route(/unpkg\.com.*leaflet\.js/, r => r.fulfill({ contentType: 'application/javascript', body: LJS }));
  await ctx.route(/unpkg\.com.*leaflet\.css/, r => r.fulfill({ contentType: 'text/css', body: LCSS }));
  await ctx.route(/tile\.openstreetmap\.org/, r => r.fulfill({ contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256"><rect width="256" height="256" fill="#e8ecef"/><path d="M0 128H256M128 0V256" stroke="#fff" stroke-width="10"/></svg>' }));
  await ctx.route(/overpass-api\.de/, r => r.fulfill({ contentType: 'application/json', body: JSON.stringify({ elements: [
    { type: 'node', lat: -20.125, lon: -40.305, tags: { shop: 'car_repair', name: 'Oficina do Beto', phone: '+55 27 3333-4444', 'addr:street': 'Rua A', 'addr:housenumber': '10' } },
    { type: 'node', lat: -20.13, lon: -40.29, tags: { amenity: 'fuel', brand: 'Shell' } },
    { type: 'way', center: { lat: -20.14, lon: -40.31 }, tags: { shop: 'tyres', name: 'Borracharia Central', opening_hours: 'Mo-Sa 08:00-18:00' } },
    { type: 'node', lat: -20.12, lon: -40.32, tags: { shop: 'car_parts', name: 'Auto Peças Serra' } },
    { type: 'node', lat: -20.135, lon: -40.3, tags: { amenity: 'car_wash', name: 'Lava Rápido' } }] }) }));
  await ctx.route(/nominatim\.openstreetmap\.org/, r => r.fulfill({ contentType: 'application/json', body: JSON.stringify([{ lat: '-20.128', lon: '-40.307' }]) }));
  await ctx.route(/supabase\.co\/auth\/v1\/otp/, r => { log.push('otp'); r.fulfill({ contentType: 'application/json', body: '{}' }); });
  await ctx.route(/supabase\.co\/auth\/v1\/verify/, r => { log.push('verify'); r.fulfill({ contentType: 'application/json', body: JSON.stringify(SESSION()) }); });
  await ctx.route(/supabase\.co\/auth\/v1\/(user|token|logout)/, r => r.fulfill({ contentType: 'application/json', body: JSON.stringify(r.request().url().includes('user') ? SESSION().user : r.request().url().includes('logout') ? {} : SESSION()) }));
  await ctx.route(/supabase\.co\/rest\/v1\/rpc\/(\w+)/, r => { const fn = r.request().url().split('/').pop().split('?')[0]; const a = JSON.parse(r.request().postData() || '{}'); const res = rpc(fn, a); log.push(fn); r.fulfill({ contentType: 'application/json', body: JSON.stringify(res) }); });
  await ctx.route(/supabase\.co\/functions\/v1\/assinatura/, r => r.fulfill({ contentType: 'application/json', body: JSON.stringify({ url: 'http://app.local/index.html?assinatura=ok' }) }));
  await ctx.route(/^http:\/\/app\.local\/(.*)$/, r => { let p = r.request().url().replace('http://app.local/', '').split('#')[0].split('?')[0] || 'index.html'; const f = path.join(SRC, p); if (!fs.existsSync(f)) return r.fulfill({ status: 404, body: '' }); const ct = p.endsWith('.html') ? 'text/html' : p.endsWith('.js') ? 'application/javascript' : p.endsWith('.png') ? 'image/png' : p.endsWith('.webmanifest') ? 'application/manifest+json' : 'text/plain'; r.fulfill({ contentType: ct, body: fs.readFileSync(f) }); });
}

(async () => {
  const b = await chromium.launch({ args: ['--lang=pt-BR'] });
  const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, locale: 'pt-BR', geolocation: { latitude: -20.128, longitude: -40.307 }, permissions: ['geolocation'] });
  const log = [], erros = [];
  await setup(ctx, log);
  const p = await ctx.newPage();
  p.on('pageerror', e => erros.push('pageerror: ' + e.message));
  p.on('console', m => { if (m.type() === 'error') erros.push('console: ' + m.text()); });
  const shot = async n => { await p.waitForTimeout(400); await p.screenshot({ path: `${OUT}/${n}.jpg`, type: 'jpeg', quality: 80, fullPage: true }); };
  const visivel = async () => p.evaluate(() => document.querySelector('section.on')?.dataset.v);
  const passos = [];
  const ok = (n, c) => passos.push((c ? 'OK   ' : 'FALHA') + ' ' + n);

  // legado: dados do app antigo no aparelho
  await p.goto('http://app.local/index.html');
  await p.evaluate(() => localStorage.setItem('meu-carro.v1', JSON.stringify({ v: { nome: 'Palio velho', modelo: 'Palio EDX' }, a: [{ id: 'x1', data: '2026-12-01', km: 1000, litros: 30, preco: 6, total: 180, tipo: 'Gasolina', cheio: true }], g: [], l: [] })));
  await p.reload(); await p.waitForTimeout(1200);
  ok('abre na tela de login', await visivel() === 'login'); await shot('01_login');
  ok('login tem link para a landing', await p.isVisible('#ftSite a') && await p.getAttribute('#ftSite a', 'href') === './site/');
  await p.fill('#lEmail', 'jose@teste.dev'); await p.click('#lEnviar'); await p.waitForTimeout(500);
  ok('pede o código', !(await p.isHidden('#lCodF')));
  await p.fill('#lCod', '123456'); await p.click('#lEntrar'); await p.waitForTimeout(1500);
  ok('link da landing só aparece no login', await p.isHidden('#ftSite'));
  ok('sem carro -> tela adicionar', await visivel() === 'semcarro');
  ok('oferece importar dados antigos', !(await p.isHidden('#scImpWrap'))); await shot('02_semcarro');
  await p.click('#scCriar'); await p.waitForTimeout(1800);
  ok('cria carro e abre Mais', await visivel() === 'mais');
  ok('mostra código do carro', /[A-Z0-9]{4}-/.test(await p.textContent('#mCod')));
  ok('importou dados antigos', (await p.textContent('#vName')).includes('Palio velho')); await shot('03_mais');
  await p.goto('http://app.local/index.html#abastecer'); await p.waitForTimeout(1500);
  await p.fill('#fa-km', '1400'); await p.fill('#fa-l', '32'); await p.dispatchEvent('#fa-l', 'input'); await p.fill('#fa-preco', '6.1'); await p.dispatchEvent('#fa-preco', 'input');
  await p.click('#fSave'); await p.waitForTimeout(1200);
  ok('salvou e calculou consumo', (await p.textContent('#tTxt')).includes('km/l'));
  ok('sincronizou com a nuvem', log.includes('carro_salvar') && DB.carros[1].dados.a.length === 2);
  await p.click('nav a[href="#painel"]'); await p.waitForTimeout(500); await shot('04_painel');
  await p.click('nav a[href="#mais"]'); await p.waitForTimeout(600);
  ok('aba Trabalho escondida para quem não trabalha', await p.isHidden('#navTrab'));
  await p.check('#v-trab'); await p.click('#vForm button[type=submit]'); await p.waitForTimeout(700);
  ok('aba Trabalho aparece ao marcar', await p.isVisible('#navTrab'));
  await p.click('nav a[href="#trabalho"]'); await p.waitForTimeout(600);
  await p.selectOption('#tr-fonte', 'Uber'); await p.fill('#tr-valor', '250'); await p.fill('#tr-km', '180'); await p.fill('#tr-horas', '8'); await p.click('#trForm button[type=submit]'); await p.waitForTimeout(600);
  await p.selectOption('#tr-fonte', '99'); await p.fill('#tr-valor', '100'); await p.click('#trForm button[type=submit]'); await p.waitForTimeout(800);
  const res = await p.textContent('#trRes');
  ok('resumo mostra ganhos, lucro e custo por km', res.includes('350,00') && res.includes('Custo por km') && res.includes('Por aplicativo'));
  ok('ganhos sincronizados', (DB.carros[1].dados.r || []).length === 2 && DB.carros[1].dados.v.trabalho === true);
  await shot('04c_trabalho');
  await p.click('nav a[href="#manutencao"]'); await p.waitForTimeout(600);
  const dv = new Date(Date.now() + 10 * 864e5); const dvs = dv.getFullYear() + '-' + String(dv.getMonth() + 1).padStart(2, '0') + '-' + String(dv.getDate()).padStart(2, '0');
  await p.click('#dPresets [data-pre^="IPVA"]'); await p.fill('#dv-data', dvs); await p.click('#dForm button[type=submit]'); await p.waitForTimeout(900);
  ok('vencimento IPVA aparece', (await p.textContent('#dList')).includes('vence em 10 dias'));
  ok('vencimento não aparece nos lembretes por km', !(await p.textContent('#lList')).includes('IPVA'));
  await shot('04b_vencimentos');
  await p.click('#dList [data-renov]'); await p.waitForTimeout(700);
  ok('pago/renovado passa para o ano seguinte', (await p.textContent('#dList')).includes('/' + (dv.getFullYear() + 1)));
  ok('vencimento sincronizado', DB.carros[1].dados.l.some(x => x.venc && x.nome === 'IPVA'));
  await p.click('nav a[href="#mapa"]'); await p.waitForTimeout(1200); await p.fill('#mpBusca','Serra, ES'); await p.click('#mpBuscaF button'); await p.waitForTimeout(1800);
  ok('mapa lista lugares', (await p.$$('#mpList .lugar')).length >= 4); await shot('05_mapa');
  await p.click('nav a[href="#mais"]'); await p.waitForTimeout(800);
  await p.click('#hCriar'); await p.waitForTimeout(900);
  ok('criou link do histórico', (await p.$$('#hLinks .row')).length === 1);
  ok('preferências vêm com 90% por padrão', (await p.inputValue('#np-pct')) === '90');
  await p.selectOption('#np-pct', '80'); await p.selectOption('#np-hora', '20'); await p.click('#nPrefs button[type=submit]'); await p.waitForTimeout(700);
  ok('salvou preferências de aviso', DB.prefs && DB.prefs.pct === 80 && DB.prefs.hora === 20 && DB.prefs.dias === 30);
  await p.fill('#c-msg', 'O mapa não abriu no meu celular'); await p.click('#cForm button[type=submit]'); await p.waitForTimeout(900);
  ok('enviou chamado', (await p.$$('#cList .row')).length === 1); await shot('06_mais2');
  const tok = Object.keys(DB.links)[0];
  const h = await ctx.newPage(); h.on('pageerror', e => erros.push('historico: ' + e.message));
  await h.goto('http://app.local/historico.html?t=' + tok); await h.waitForTimeout(1200);
  ok('histórico público abre', !(await h.isHidden('#conteudo'))); await h.screenshot({ path: `${OUT}/07_historico.jpg`, type: 'jpeg', quality: 80, fullPage: true });
  // venda
  await p.click('#vdBtn'); await p.waitForTimeout(300); await p.fill('#askIn', 'VENDI'); await p.click('#askYes'); await p.waitForTimeout(900);
  ok('venda gera código novo', !(await p.isHidden('#vdOk')));
  await p.click('#vdFim'); await p.waitForTimeout(1500);
  ok('após venda, volta para adicionar carro', await visivel() === 'semcarro');
  // comprador (mesmo usuário, simulado) entra com o código novo
  const novo = DB.carros[1].codigo;
  await p.fill('#scCod', novo); await p.click('#scEntrarF button[type=submit]'); await p.waitForTimeout(1800);
  DB.membros.push({ g: 1, u: USER.id, p: 'dono', email: USER.email });
  await p.evaluate(() => location.hash = 'painel'); await p.waitForTimeout(500);
  // demo
  await p.evaluate(() => localStorage.clear());
  const d = await ctx.newPage(); d.on('pageerror', e => erros.push('demo: ' + e.message));
  await d.goto('http://app.local/index.html'); await d.waitForTimeout(1200);
  const naLogin = await d.evaluate(() => document.querySelector('section.on')?.dataset.v);
  if (naLogin === 'login') { await d.click('#login .demoBtn'); await d.waitForTimeout(600); ok('modo exemplo abre', await d.evaluate(() => document.querySelector('section.on')?.dataset.v) === 'painel'); }
  else ok('modo exemplo abre', false);
  // desktop
  const dk = await b.newContext({ viewport: { width: 1280, height: 860 }, locale: 'pt-BR' }); await setup(dk, []);
  const q = await dk.newPage(); q.on('pageerror', e => erros.push('desktop: ' + e.message));
  await q.goto('http://app.local/index.html'); await q.waitForTimeout(1000); await q.screenshot({ path: `${OUT}/08_login_desktop.jpg`, type: 'jpeg', quality: 80 });
  console.log(passos.join('\n'));
  console.log('ERROS:', erros.length ? erros.join('\n') : 'nenhum');
  console.log('RPCs:', [...new Set(log)].join(', '));
  await b.close();
  // sem isto o npm test terminaria como sucesso mesmo com FALHA na lista
  const falhas = passos.filter(x => x.startsWith('FALHA')).length;
  if (falhas || erros.length) { console.log(`TESTE DO APP FALHOU: ${falhas} verificação(ões), ${erros.length} erro(s) de página`); process.exitCode = 1; }
})();
