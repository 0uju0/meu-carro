# Tanque Cheio — instruções para o Claude Code

App de controle do carro (consumo, gastos, lembretes, vencimentos, perfil de motorista), vendido por assinatura de R$ 12,70/mês com 7 dias grátis. Dono: José (Serra-ES). Responda sempre em português do Brasil, em linguagem simples.

## Onde está cada coisa

| O quê | Onde |
|---|---|
| App do cliente (PWA, uma página) | `index.html` |
| Painel de gestão (chave de admin) | `admin.html` |
| Histórico público para venda do carro | `historico.html` |
| Termos e privacidade (LGPD) | `termos.html`, `privacidade.html` |
| Landing page estática, sem JavaScript (https://0uju0.github.io/meu-carro/site/) | `site/index.html`, imagens em `site/img/` |
| Service worker, manifesto, ícones | `sw.js`, `manifest.webmanifest`, `icons/` |
| Banco (Postgres/Supabase), em ordem de aplicação | `supabase/sql/01` a `09` |
| Funções do servidor (Deno) | `supabase/functions/assinatura`, `stripe-webhook`, `lembretes` |
| Testes de ponta a ponta (backend falso) | `tests/` |
| Regera as imagens da landing quando o visual do app mudar (`cd tests && npm install && npm run bundle && node capturas_landing.js`) | `tests/capturas_landing.js` |
| Manter o banco ativo (a cada 2 dias) | `.github/workflows/manter-ativo.yml` |

Site no ar: https://0uju0.github.io/meu-carro/ (GitHub Pages, branch `main`, publica em ~1 min após o push).

## Arquitetura
- Front-end estático sem build: HTML + JS puro em módulo, `supabase-js` **versão fixa 2.121.0** via jsdelivr, Leaflet 1.9.4 via unpkg (mapa), OpenStreetMap/Overpass/Nominatim.
- Supabase projeto `tanque-cheio` (ref `fgqpcbmrsqiuhnesnqnv`, São Paulo). Chave publishable no HTML (pública por natureza).
- **Todas as tabelas com RLS e sem policies**: o app só fala com o banco por funções `security definer` (RPC) que conferem `auth.uid()` e o papel no carro (dono/família). Não crie policies nem acesso direto a tabelas.
- Dados do carro em `garagens.dados` (jsonb): `{v:{nome,modelo,placa,tanque,trabalho}, a:[abastecimentos], g:[gastos], l:[lembretes {id,nome,km,meses,uKm,uData} ou vencimentos {id,nome,venc,anos}], r:[ganhos {id,data,fonte,valor,km,horas}]}`. Ao mudar o formato, mantenha compatibilidade com dados antigos (`norm()` no index.html).
- Login por código no e-mail (OTP do Supabase Auth); sessão fica salva no aparelho.
- Assinatura: Stripe Checkout + portal; o status só muda pelo webhook assinado (`stripe-webhook`). Hoje a Stripe está em **modo de teste**.
- Notificações: Web Push (VAPID). `lembretes` roda por pg_cron 4x/dia (8h, 12h, 16h, 20h de Brasília) e a limpeza LGPD 1x/dia (3h07), com o cabeçalho `x-segredo` guardado em `public.config`.

## Regras de segurança (não quebrar)
- Nunca colocar chaves secretas no código. Elas ficam em Supabase › Edge Functions › Secrets: `STRIPE_SECRET_KEY`, `STRIPE_PRICE_ID`, `STRIPE_WEBHOOK_SECRET`, `SMTP_USER`, `SMTP_PASS`.
- Tudo que vem do usuário passa por `esc()` antes de ir para `innerHTML`.
- As 3 páginas têm **Content-Security-Policy** em `<meta>`: ao usar um domínio externo novo, inclua-o no CSP, senão ele é bloqueado.
- Tabela nova: `enable row level security`, `revoke all ... from anon, authenticated`, `grant ... to service_role` (o projeto foi criado sem "Grant API access"). Função nova exposta: `revoke ... from public, anon` e `grant execute ... to authenticated` (ou `anon` só quando for pública de propósito).
- Limites existentes: 10 códigos errados/hora, 10 carros por conta, 8 pessoas por carro, 20 links de histórico por carro, 10 aparelhos de notificação, 10 chamados/dia. Estudo completo no doc "tanque-cheio-seguranca" do projeto Carros.
- As funções Edge estão com "Verify JWT" desligado e validam sozinhas (token do usuário ou `x-segredo`).

## Como trabalhar
1. Alterar o código e rodar os testes: `cd tests && npm install && npx playwright install chromium && npm test` (usam um Supabase falso em memória; não tocam no banco real). Screenshots ficam em `tests/out/`. Ao criar uma função nova no app, adicione a RPC ao backend falso de `tests/teste_app.js` e um passo de teste.
2. Mudança no banco: criar `supabase/sql/10-....sql` (nunca editar os já aplicados) e aplicar no SQL Editor do Supabase.
3. Mudança numa função: editar `supabase/functions/<nome>/index.ts` e publicar (painel do Supabase ou `supabase functions deploy <nome> --no-verify-jwt`).
4. Publicar o site: commit e push em `main`.
5. Não mexer na Stripe, no Supabase de produção ou em secrets sem pedir ao José.

## Pendências técnicas conhecidas
- Passar a Stripe para produção quando a empresa (CNPJ) existir: recriar produto/preço, webhook e portal e trocar os 3 secrets.
- Preencher `[NOME DA EMPRESA]`, `[CNPJ]`, `[NOME DO ENCARREGADO]`, `[E-MAIL DO ENCARREGADO]` em termos/privacidade e colocar CNPJ e contato no rodapé.
- E-mail definitivo com domínio próprio (hoje Gmail provisório no SMTP do Supabase Auth).
- Versão para outros países: extrair os textos para tradução (es/en), moeda e datas por país, documentos de cada país no lugar de IPVA/licenciamento/CNH.

## Projeto "Carros" no claude.ai (documentos e estudos)
Os documentos de negócio ficam no projeto **Carros**: `sistema-meu-carro` (visão geral, pronto/falta, guia "Como fazer"), `tanque-cheio-seguranca` (estudo de segurança) e o doc "Plano da ME em sociedade". Se esta sessão estiver ligada ao projeto Carros, leia-os quando a tarefa envolver preço, empresa, LGPD ou segurança, e atualize o `sistema-meu-carro` quando uma mudança no app alterar o que está escrito lá.
