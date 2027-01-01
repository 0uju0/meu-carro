# Tanque Cheio

Responda em português (Brasil).

## Projeto
- PWA em HTML/JS puro (`index.html`, `admin.html`, `historico.html`, `sw.js`), publicado no GitHub Pages.
- Dados no Supabase, acessados por funções RPC.
- `.github/workflows/manter-ativo.yml` evita que o banco gratuito seja pausado.

## Cuidados
- Há usuários com dados salvos: preservar compatibilidade e não apagar dados.
- Repositório público: só a chave pública (publishable) pode aparecer no código.
- Ao mudar arquivos em cache, atualizar a versão em `sw.js`.
- Testar em tela de celular antes de publicar.
