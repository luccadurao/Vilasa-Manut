# Vilasa-Manut — regras do projeto

Sistema de gestão de manutenção (CMMS) vendido como produto modular: cada cliente
liga só os módulos que contratou. A Vilasa é a empresa 1 e o primeiro cliente.
Leia este arquivo inteiro antes de qualquer tarefa. O guia de uso para o dono do
projeto está em `docs/agentes/README.md`.

## Idioma

Tudo em português do Brasil: código novo (nomes de função e variável seguem o que
já existe), comentários, mensagens de commit, títulos e textos de PR, telas.

## Como o projeto é montado

- Site estático, sem build. A Vercel serve os arquivos da raiz como estão.
  Não adicione bundler, framework nem `package.json` na raiz.
- `ferramentas/` tem o único `package.json`, só para o CI e para quem desenvolve.
- Banco: Supabase (Postgres 17). **Um projeto Supabase por cliente.**
  - Produção da Vilasa: projeto `yoignpytyegagpfuvoxu` ("Painel de Manutenção").
  - Homologação: projeto `zqjgruwmqomgguxoxiuv` ("Vilasa Homologação").
- `nucleo/` — núcleo da plataforma: registro de módulos, contrato, permissões,
  carregador, QR, cadastro de ativos. `nucleo/tipos.js` define o contrato (JSDoc).
  O núcleo é dividido em partes (`base`, `resolver`, `permissoes`, `sessao`,
  `telas`, `marca`, `carregador`, `termos`, `formatar`, `cadastros`, `servicos`,
  `modulos`), carregadas nessa ordem antes de
  `nucleo/nucleo.js`, que monta o `Plataforma`. As partes conversam por um objeto
  interno que some do `window` no fim; parte nova entra na lista de
  `scripts/carregar-sandbox.js`, no `index.html`, no `qr.html` e no `sw.js`.
  O objeto global é `Plataforma` (`Vilasa` é só um apelido antigo; não use em
  código novo). `nucleo/produto.js` tem o nome do produto e os prefixos do que
  fica no aparelho (`PlataformaProduto.chave('...')`): nenhuma chave `vilasa_`
  nova. `nucleo/contexto.js` guarda o estado comum (`usuarioLogado`,
  `localAtivoId`, `cacheLocais`, `cacheAtivos`…) como propriedade de `window`:
  nunca declare esses nomes com `let`/`const`. `obraAtivaId`, `cacheObras` e
  `cacheEquipamentos` são apelidos antigos.
- `config.js` — escolhe o banco pelo endereço. Só os endereços listados em
  `AMBIENTES.producao` usam produção; preview, `localhost` e endereço novo caem
  na homologação. Cliente novo em produção = endereço novo nessa lista, com
  `site`, `empresa_padrao` e `marca` dele.
- `modulos/<id>/manifesto.js` — manifesto declarativo de cada módulo, no
  contrato v2 (`nucleo/tipos.js`): dependências (`depende.nucleo` sempre),
  permissões, cargos padrão, telas, relatórios, ações de QR e também as
  `tabelas` e `rpcs` de que é dono, os serviços que `fornece` e `consome`,
  `eventos`, `config` e `offline`. `modulos/indice.js` lista os módulos e é a
  única lista: as páginas carregam os manifestos por ele (`nucleo/manifestos.js`),
  o `sw.js` monta o precache com ele e a fila offline acha o dono de cada item
  pelo `offline` do manifesto. Nunca liste manifesto ou módulo à mão nesses lugares.
  `scripts/contrato-v2.js` (no validador) recusa tabela sem dono ou com dois
  donos, `consome` sem fornecedor nas dependências, evento ouvido que ninguém
  emite e função citada que não existe.
  Em runtime, o módulo entrega suas funções por `Plataforma.definirModulo(id, {
  iniciar(ctx), parar, telas, relatorios, qr, funcoes, servicos })` e recebe o
  `ctx` de `nucleo/ctx.js`: `ctx.servico`, `ctx.eventos`, `ctx.offline`, `ctx.db`
  e `ctx.config` só aceitam o que o manifesto declara. Módulo novo não põe
  função solta no `window`. O núcleo isola a falha de cada tela
  (`Plataforma.telas.abrir`) e mostra só os módulos carregados para a empresa.
  A tela dos 7 módulos atuais ainda vive no arquivo da raiz que o manifesto
  aponta (`os_rep.js`, `frota.js`, `pcm_sap.js`, `estoque.js`, `diesel.js`,
  `kpis.js`, `admin.js`), por funções globais (compatibilidade, com aviso).
- Base comum do núcleo: `Plataforma.formatar` (data, hora, moeda, número e
  CPF/CNPJ pelo locale/moeda/fuso da empresa; nunca `toLocaleString('pt-BR')`
  fixo em código novo), `Plataforma.util` (`esc`, `paginar`) e os cadastros
  `pessoas`, `parceiros`, `centros_custo`, `unidades_medida` e `campos_extras`
  (tela "Cadastros", permissões `nucleo.cadastros.*`). Módulo novo usa esses
  cadastros por FK (`empresa_id`, `id`); não cria tabela própria de pessoa,
  cliente, fornecedor, centro de custo ou unidade.
- Serviços comuns do núcleo (0010), também pelo `ctx.servico('nucleo.…')`:
  numeração no banco (trigger `app.numerar('<modulo>.<serie>', '<coluna>')`,
  sem buraco), auditoria no banco (`SELECT app.auditar_tabela('public.<tabela>')`
  na migração do módulo; nada de gravar histórico pelo front),
  `Plataforma.anexos` (bucket privado `anexos`, caminho
  `<empresa>/<modulo>/<tabela>/<registro>/<arquivo>`), `Plataforma.notificacoes`
  (aviso para perfil ou cargo; sininho no topo; dentro de RPC de módulo, use
  `app.notificar`) e `Plataforma.calendario` (feriados, turnos, `dia_util`).
  Módulo novo não cria tabela própria de anexo, aviso, histórico ou feriado.
- `offline_sync.js` — fila offline (por empresa e módulo) e cache.
- `sw.js` — service worker; `nucleo/versao.js` — versão do app servido.
- `banco/migracoes/` — migrações numeradas; `banco/migracoes/reverter/` — reversões;
  `banco/docs/testes_NNNN.sql` — testes SQL só de leitura de cada migração
  (trecho que só vale logo depois da própria migração fica entre as linhas
  `-- pontual:inicio` e `-- pontual:fim`; a regressão pula esse trecho).
- `scripts/testar-sql-local.sh` — aplica todas as migrações num Postgres 17 vazio,
  com idempotência, testes, login simulado e reversão da última. Roda no CI (job `banco`).
- `test/*.test.js` — testes `node --test`; `scripts/validar-manifestos.js` — validador.

## Regras que não se quebram

1. **Nunca grave no banco de produção.** Nada de `apply_migration`, `execute_sql`
   com escrita, `psql` ou script contra `yoignpytyegagpfuvoxu`. Leitura só quando o
   Lucca pedir. Toda mudança de banco é testada na homologação primeiro, e a
   aplicação na produção é feita pelo Lucca.
2. **Nunca dê push nem merge em `main` ou `homologacao`.** Trabalhe sempre numa
   branch `claude/<assunto-curto>` e abra PR para `homologacao`. Quem faz o merge
   é o Lucca. A `main` é a produção.
3. **Commits principais precisam de aprovação.** Commits e pushes na sua branch de
   trabalho estão liberados. Merge de PR, push em branch protegida, aplicação de
   migração em qualquer banco e exclusão de dados: pare e peça aprovação, dizendo
   em uma frase o que vai acontecer.
4. **Migração SQL**:
   - arquivo novo e numerado (`NNNN_assunto.sql`); nunca edite uma migração já
     aplicada em algum banco — correção é arquivo novo;
   - idempotente (`IF NOT EXISTS`, `CREATE OR REPLACE`, `ON CONFLICT`);
   - reversão em `reverter/NNNN_assunto_reverter.sql`;
   - teste em `banco/docs/testes_NNNN.sql` (só `SELECT` e asserts, `RAISE` se divergir);
   - toda tabela de negócio tem `empresa_id`, RLS ligado e nenhum grant para `anon`;
   - toda tabela com `empresa_id` recebe a política restritiva `isolamento`
     (só a empresa da sessão e só com o módulo dono ligado): na migração,
     `SELECT app.isolar_tabela('public.<tabela>', '<modulo dono>')`, com o dono
     igual a `manifesto.tabelas` (o validador confere; o teste da 0011 recusa
     tabela sem a política). Permissão de gravação vai em política própria
     com `app.pode('<modulo>.<acao>')`, nunca `app.tem_cargo`;
   - catálogo de módulos e permissões só pelo bloco de
     `node scripts/gerar-catalogo-sql.js` (o validador confere o último bloco);
     o cargo com tudo é `cargos.todas_permissoes`, nunca o nome `admin` no código;
   - função `SECURITY DEFINER` tem `search_path` vazio e chama
     `app.exigir('<modulo>.<acao>')`. Exceções do portal público, de propósito:
     `resolver_login`, `meu_perfil`, `qr_equipamento`, `lancar_horimetro`.
     Também sem `exigir`: funções de trigger (`app.auditar`, `app.numerar`),
     auxiliares das políticas, que só respondem sim/não ou o id da sessão
     (`app.empresa_atual`, `app.perfil_atual`, `app.cargos`, `app.pode`,
     `app.modulo_ativo`, `app.pode_anexo`), e as internas sem grant ao app
     (`app.proximo_numero`, `app.notificar`, `app.modulo_ativo_na`,
     `app.isolar_tabela`, `app.eh_operador`).
     As RPCs `plataforma_*` (ligar e desligar módulo, 0012) chamam
     `app.exigir_operador()` em vez de `exigir`: são do operador da plataforma
     (`plataforma_usuarios`, quem administra o produto), não de cargo da empresa;
   - toda migração a partir da 0012 traz o bloco de assinaturas
     (`node scripts/gerar-catalogo-sql.js --checksums NNNN`, md5 do conteúdo das
     anteriores; o validador confere). Migração aplicada e editada depois faz a
     próxima parar. Migração própria de módulo registra `escopo='modulo'` com o
     `modulo_id`;
   - a versão de cada módulo no banco (`modulos.versao_atual`) vem do bloco de
     catálogo (`major.minor.0`). O app não carrega módulo com `major.minor` mais
     novo que o do banco: subir o `minor` do manifesto pede migração com bloco
     de catálogo novo; correção só de tela sobe só o último número.
     Anexo de módulo exige `nucleo.anexos.*` e `<modulo>.ver` (`app.pode_anexo`):
     módulo que consome `nucleo.anexos` declara `<id>.ver`.
5. **Permissões vêm do manifesto.** Não teste cargo pelo nome no código
   (`if (cargo === 'pcm')`). Use `Plataforma.permissoes.pode('<modulo>.<acao>')` no front e
   `app.pode(...)`/`app.exigir(...)` no banco.
6. **O núcleo não conhece módulo pelo nome.** Ele percorre o que os manifestos
   registraram. Módulo que depende de outro declara em `depende`.
7. **Suba `nucleo/versao.js`** (`vNN`) em todo PR que altere arquivo entregue ao
   navegador. O service worker usa esse valor para trocar o cache.
8. **Offline primeiro.** Lançamento de campo (horímetro, OS, movimento de
   estoque) tem que funcionar sem rede e entrar na fila de `offline_sync.js`.
   O horímetro só sobe; correção só por `corrigir_leitura`, com cargo.
9. **Termos e nomes genéricos.** O produto é vendido para empresas de qualquer
   ramo. Nada de "Obra", "Equipamento" ou nome de cliente fixo em código ou tela
   nova: use `Plataforma.termo('local.nivel1')`, `Plataforma.termo('ativo')` etc.
   (chaves em `TERMOS_PADRAO`, `nucleo/termos.js`; o padrão é Local/Ativo) e
   `Plataforma.marca.nome()` para o nome da empresa. Variável nova usa `local`,
   não `obra`.
10. **Sem segredos no repositório.** A chave `anon` no `config.js` é pública por
    natureza; nada além disso (service role, senhas, tokens) entra no git.

## Antes de abrir PR (sempre)

```bash
node scripts/validar-manifestos.js
node --test test/*.test.js
npm ci --prefix ferramentas && npm run types --prefix ferramentas
```

Peça ao subagente `testador` para rodar isso e devolver só o que falhou.
Se mexeu em `banco/`, chame o `revisor-banco`. Por último, o `revisor-codigo`.
Corrija o que eles apontarem e rode de novo até passar.

## Como trabalhar uma tarefa

1. Entenda o pedido. Se houver ambiguidade que muda o resultado, pergunte uma
   vez, com opções. Se não, siga e registre a suposição no PR.
2. Planeje: arquivos, migração, testes, risco. Em tarefa grande, mostre o plano
   e espere o "ok".
3. Crie a branch `claude/<assunto>` a partir de `origin/homologacao`.
4. Implemente em passos pequenos, com commits descritivos em português.
5. Verifique (seção acima).
6. Abra o PR para `homologacao` no padrão de `docs/agentes/modelo-pr.md`.
7. Responda ao Lucca com: o que mudou, como testar no preview, o que precisa de
   aprovação. Ele usa muito o celular: seja curto e direto.

## Pendências conhecidas

- Provisionamento de cliente novo (banco próprio) ainda não é automatizado; ver a
  skill `provisionar-cliente`.
