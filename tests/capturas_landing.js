// Gera as imagens da landing (site/img/*.jpg) a partir do modo de exemplo do app,
// usando o mesmo backend falso do teste_app.js. Rodar: cd tests && node capturas_landing.js
const fs = require('fs'), path = require('path'), Module = require('module');
const src = fs.readFileSync(path.join(__dirname, 'teste_app.js'), 'utf8');
const head = src.slice(0, src.indexOf('(async () => {'));
const mod = new Module(path.join(__dirname, '_cap.js')); mod.paths = Module._nodeModulePaths(__dirname);
mod.filename = path.join(__dirname, '_cap.js');
mod._compile(head.replace(/__dirname/g, JSON.stringify(__dirname)) + '\nmodule.exports={setup,chromium};', mod.filename);
const { setup, chromium } = mod.exports;
const OUT = path.join(__dirname, '..', 'site', 'img');
fs.mkdirSync(OUT, { recursive: true });

(async () => {
  const b = await chromium.launch();
  const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, colorScheme: 'light' });
  await setup(ctx, []);
  const p = await ctx.newPage();
  await p.clock.install({ time: new Date('2026-12-14T10:00:00') });
  await p.goto('http://app.local/index.html'); await p.waitForTimeout(1500);
  await p.click('#login .demoBtn'); await p.waitForTimeout(800);
  // liga o perfil de motorista e lança alguns ganhos
  await p.evaluate(() => { location.hash = 'mais' }); await p.waitForTimeout(500);
  await p.check('#v-trab'); await p.click('text=Salvar dados do carro'); await p.waitForTimeout(500);
  await p.evaluate(() => { location.hash = 'trabalho' }); await p.waitForTimeout(500);
  for (const [d, f, v, k, h] of [['2026-11-27', 'Uber', '212', '180', '8'], ['2026-11-28', '99', '188', '165', '7'], ['2026-11-29', 'Uber', '240', '205', '9'], ['2026-11-30', 'inDrive', '196', '170', '7.5']]) {
    await p.fill('#tr-data', d); await p.selectOption('#tr-fonte', f); await p.fill('#tr-valor', v); await p.fill('#tr-km', k); await p.fill('#tr-horas', h);
    await p.click('#trForm button[type=submit]'); await p.waitForTimeout(300);
  }
  await p.addStyleTag({ content: 'nav,.tabs,[class*=nav]{position:static!important} .toast,#toast{display:none!important}' });
  const go = async v => { await p.evaluate(v => { location.hash = v }, v); await p.waitForTimeout(3500); await p.evaluate(() => scrollTo(0, 0)); };
  // recorta a partir do bloco que contém o título, com a altura (px CSS) indicada
  async function bloco(view, titulo, altura, nome) {
    await go(view);
    const h = p.locator(`section[data-v=${view}] :is(h2,h3)`, { hasText: titulo }).first();
    const el = h.locator('xpath=ancestor::*[parent::section][1]');
    const bb = await el.boundingBox(); const y = bb.y + await p.evaluate(() => scrollY);
    await p.screenshot({ path: path.join(OUT, nome + '.jpg'), type: 'jpeg', quality: 86, fullPage: true, clip: { x: bb.x, y, width: bb.width, height: altura } });
    console.log('ok', nome);
  }
  await go('painel');
  await p.screenshot({ path: path.join(OUT, 'app-painel.jpg'), type: 'jpeg', quality: 86, clip: { x: 0, y: 0, width: 390, height: 570 } }); console.log('ok app-painel');
  // 620: corta antes da linha "Este navegador não recebe notificações", que só aparece no navegador de teste
  await bloco('manutencao', 'Lembretes', 620, 'app-lembretes');
  await bloco('trabalho', 'Resumo', 790, 'app-trabalho');
  await bloco('painel', 'Consumo por tanque', 650, 'app-gastos');
  await b.close();
})();
