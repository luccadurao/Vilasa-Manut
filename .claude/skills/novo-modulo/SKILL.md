---
name: novo-modulo
description: Cria um módulo novo do Vilasa-Manut no padrão da plataforma (manifesto, tela, permissões, catálogo no banco, precache, testes). Use quando pedirem um módulo ou funcionalidade que o cliente possa ligar e desligar separadamente.
argument-hint: "[nome do módulo e o que ele faz]"
---
Crie o módulo: $ARGUMENTS

Antes de escrever, leia `CLAUDE.md`, `nucleo/tipos.js` (tipo `Manifesto`) e um
manifesto parecido em `modulos/*/manifesto.js` — o `diesel` é um bom modelo de
módulo que depende de outro.

## 1. Defina e confirme (mostre ao Lucca antes de codar)

- `id` curto em minúsculas, sem acento (ex.: `pneus`), e `nome` de tela.
- De quais módulos depende (`depende`) e quais são opcionais (`opcionais`).
- Permissões no formato `<id>.<acao>` (ex.: `pneus.ver`, `pneus.gerenciar`) e
  quais cargos recebem cada uma por padrão (`cargos_padrao`).
- Telas, relatórios e ações de QR que o módulo vai ter.
- Tabelas e RPCs novas no banco (o módulo é dono delas: `tabelas`, `rpcs`).
- O que usa de outro módulo (`consome`) e o que oferece (`fornece`). Ler
  tabela de outro módulo direto não vale: peça o serviço dele. Cadastros comuns
  (local, ativo) são do núcleo.
- Eventos que emite e ouve, configuração por empresa (`config`) e o que vai
  para a fila offline (`offline`).

## 2. Arquivos

1. `modulos/<id>/manifesto.js` — siga o tipo `Manifesto` (contrato v2); comece
   com `estagio: 'beta'` e `versao: '0.1.0'`, `depende: { nucleo: '^1.0.0', … }`
   e `tabelas` (mesmo que vazia). Acrescente o id em `modulos/indice.js`.
2. Script da tela: `modulos/<id>/<id>.js` (módulo novo não vai para a raiz).
   Registre tudo com `Plataforma.definirModulo('<id>', { iniciar(ctx), parar,
   telas, relatorios, qr, funcoes, servicos })`, sem função solta no `window`.
   Use o `ctx` para tudo que sai do módulo: `ctx.db` (só tabelas suas e do
   núcleo), `ctx.servico` (o que está em `consome`), `ctx.eventos`,
   `ctx.offline` e `ctx.config`. O modelo está em `test/fixtures/modulo-exemplo/`.
   Formate data, moeda e número com `ctx.formatar` (pelo locale da empresa) e
   leia em páginas com `Plataforma.util.paginar`. Pessoa, cliente, fornecedor,
   centro de custo e unidade vêm dos cadastros do núcleo (FK + serviços
   `nucleo.pessoas`/`nucleo.parceiros`): não crie tabela própria disso.
   Anexo, aviso e calendário também são do núcleo: `ctx.servico('nucleo.anexos')`,
   `'nucleo.notificacoes'` e `'nucleo.calendario'` (ponha em `consome`). Número
   sequencial (pedido nº, OS nº) e histórico de alteração são do banco: na
   migração do módulo, trigger `app.numerar('<id>.<serie>', '<coluna>')` e
   `SELECT app.auditar_tabela('public.<tabela>')`.
   Use `Plataforma.permissoes.pode(...)` para cada ação e `Plataforma.termo(...)`
   para textos como local/ativo (nunca "Obra" ou nome de cliente fixo). Chave
   no localStorage só por `PlataformaProduto.chave(...)`. Lançamento de campo passa pela fila do
   `offline_sync.js`, levando `empresa_id` e `modulo`.
3. Páginas e service worker: não mexa. O `index.html` e o `qr.html` carregam
   os manifestos pelo índice (`nucleo/manifestos.js`), e o `sw.js` monta o
   precache com `PLATAFORMA_MODULOS`. O validador recusa manifesto fixo nesses
   três arquivos.
4. Fila offline: não mexa no `offline_sync.js`. O dono de cada item vem de
   `offline.tabelas`, `offline.rpcs` e `offline.cache` do manifesto (e, como
   reserva, de `tabelas`/`rpcs`). Ação de QR: o botão do `qr.html` chama
   `executarAcaoQr('<id da ação>')`, que acha a `funcao` declarada no manifesto
   pelo `Plataforma.resolverFuncao`. O portal não carrega o script do módulo,
   então hoje essa função mora no `qr.html`.
5. Banco: use a skill `nova-migracao` para criar as tabelas. O catálogo
   (`modulos`, `permissoes` e os pares padrão de `cargo_permissoes`) não se
   escreve à mão: rode `node scripts/gerar-catalogo-sql.js` e cole o bloco
   (entre `-- <<catalogo-gerado>>` e `-- <<fim-catalogo-gerado>>`) na migração
   nova. O validador recusa se o último bloco não bater com os manifestos.
   Ponha a matriz atual também no `testes_NNNN.sql` da migração, entre
   `-- <<matriz-traduzida>>` e `-- <<fim-matriz-traduzida>>`.
   Cada tabela nova com `empresa_id` ganha a política `isolamento` na mesma
   migração: `SELECT app.isolar_tabela('public.<tabela>', '<id>')`. Assim
   os dados somem quando a empresa desliga o módulo e voltam ao religar.
   A migração também traz o bloco de assinaturas
   (`node scripts/gerar-catalogo-sql.js --checksums NNNN`). O catálogo grava a
   versão `major.minor.0` do manifesto em `modulos.versao_atual`; o app não
   carrega o módulo se o `major.minor` do manifesto for mais novo que o do
   banco. Subiu o `minor`? Migração nova com o bloco do catálogo. Só correção
   de tela? Suba só o último número.
   Ligar o módulo para a empresa é com o operador da plataforma, na tela
   "Módulos" (`plataforma_definir_modulo`).
6. Testes em `test/`: o manifesto valida, o resolver aceita e recusa conforme
   as dependências, e cada cargo vê o que deve (siga `test/paridade.test.js`).
7. Suba `nucleo/versao.js`.

## 3. Feche

Rode o `testador`, depois o `revisor-banco` (se houve SQL) e o `revisor-codigo`.
Abra o PR para `homologacao` seguindo `docs/agentes/modelo-pr.md`, com a tabela
de quem vê o quê por cargo.
