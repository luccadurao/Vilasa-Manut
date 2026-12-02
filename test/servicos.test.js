'use strict';

// Fase 4b-2: serviços comuns do núcleo (anexos, notificações e calendário).
// O banco (0010) confere tudo de novo; aqui, o que o front barra antes.

const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { carregarPlataforma } = require('../scripts/carregar-sandbox');

const raiz = path.resolve(__dirname, '..');

/**
 * Banco falso: tabelas para leitura, registro do que foi gravado.
 * @param {Record<string, any[]>} tabelas
 */
function bancoFalso(tabelas) {
  /** @type {any[]} */
  const chamadas = [];
  const resultado = (/** @type {any[]} */ dados) => {
    const r = Promise.resolve({ data: dados, error: null });
    const encadeado = Object.assign(r, {
      eq: () => encadeado,
      in: (/** @type {string} */ coluna, /** @type {any[]} */ valores) => resultado(dados.filter((d) => valores.includes(d[coluna]))),
      order: () => encadeado,
      limit: () => Promise.resolve({ data: dados, error: null }),
      range: (/** @type {number} */ de, /** @type {number} */ ate) => Promise.resolve({ data: dados.slice(de, ate + 1), error: null })
    });
    return encadeado;
  };
  return {
    chamadas,
    from(/** @type {string} */ tabela) {
      return {
        select: () => resultado((tabelas[tabela] || []).slice()),
        insert(/** @type {any[]} */ linhas) {
          chamadas.push({ tabela, op: 'insert', linhas });
          const r = Promise.resolve({ data: null, error: null });
          return Object.assign(r, { select: () => ({ maybeSingle: () => Promise.resolve({ data: linhas[0], error: null }) }) });
        }
      };
    },
    rpc(/** @type {string} */ nome, /** @type {any} */ args) {
      chamadas.push({ op: 'rpc', nome, args });
      return Promise.resolve({ data: 'novo-id', error: null });
    },
    storage: {
      from: (/** @type {string} */ bucket) => ({
        upload(/** @type {string} */ caminho, /** @type {any} */ arquivo, /** @type {any} */ opcoes) {
          chamadas.push({ op: 'upload', bucket, caminho, opcoes });
          return Promise.resolve({ data: { path: caminho }, error: null });
        }
      })
    }
  };
}

/**
 * @param {string[]} permissoes
 * @param {Record<string, any[]>} [tabelas]
 */
function abrir(permissoes, tabelas) {
  const { Plataforma, sandbox } = carregarPlataforma(raiz);
  const db = bancoFalso(tabelas || {});
  sandbox.db = db;
  sandbox.navigator = { onLine: true };
  sandbox.usuarioLogado = { id: 'u', empresa_id: 'E1', cargos_lista: ['x'], permissoes, empresa: { id: 'E1' } };
  return { Plataforma, sandbox, db };
}

const FOTO = { name: 'Foto da peça 1.PNG', size: 2048, type: 'image/png' };

test('anexo: tamanho e tipo são conferidos antes de gastar rede', () => {
  const { Plataforma } = abrir(['nucleo.anexos.enviar']);
  const a = Plataforma.anexos;
  assert.equal(a.problemaDoArquivo(FOTO), null);
  assert.match(String(a.problemaDoArquivo({ name: 'x.pdf', size: 11 * 1024 * 1024, type: 'application/pdf' })), /10 MB/);
  assert.match(String(a.problemaDoArquivo({ name: 'x.exe', size: 10, type: 'application/x-msdownload' })), /imagem|PDF/);
  assert.match(String(a.problemaDoArquivo(null)), /Escolha/);
});

test('anexo: envia com caminho empresa/módulo/tabela/registro e registra a linha', async () => {
  const { Plataforma, db } = abrir(['nucleo.anexos.enviar', 'nucleo.cadastros.ver']);
  const linha = await Plataforma.anexos.enviar({ modulo: 'nucleo', tabela: 'pessoas', registroId: 'p1', arquivo: FOTO });
  const envio = db.chamadas.find((c) => c.op === 'upload');
  assert.equal(envio.bucket, 'anexos');
  assert.match(envio.caminho, /^E1\/nucleo\/pessoas\/p1\/\d+-Foto-da-peca-1\.PNG$/);
  assert.equal(envio.opcoes.upsert, false);
  assert.equal(linha.caminho, envio.caminho);
  assert.equal(linha.tamanho, 2048);
  assert.equal(linha.modulo_id, 'nucleo');
});

test('anexo: sem permissão, sem rede, módulo desligado ou registro inválido não envia', async () => {
  const semPermissao = abrir([]);
  await assert.rejects(semPermissao.Plataforma.anexos.enviar({ modulo: 'nucleo', tabela: 'pessoas', registroId: 'p1', arquivo: FOTO }), /não pode enviar/);

  const semRede = abrir(['nucleo.anexos.enviar', 'nucleo.cadastros.ver']);
  semRede.sandbox.navigator = { onLine: false };
  await assert.rejects(semRede.Plataforma.anexos.enviar({ modulo: 'nucleo', tabela: 'pessoas', registroId: 'p1', arquivo: FOTO }), /internet/);

  const desligado = abrir(['nucleo.anexos.enviar', 'vendas.ver']);
  await assert.rejects(desligado.Plataforma.anexos.enviar({ modulo: 'vendas', tabela: 'pedidos', registroId: '1', arquivo: FOTO }), /não está ligado/);

  const invalido = abrir(['nucleo.anexos.enviar', 'nucleo.cadastros.ver']);
  await assert.rejects(invalido.Plataforma.anexos.enviar({ modulo: 'nucleo', tabela: 'pessoas', registroId: '../x', arquivo: FOTO }), /registro/);

  // Sem ver o módulo dono (mesma regra de app.pode_anexo no banco).
  const semVerModulo = abrir(['nucleo.anexos.enviar', 'nucleo.anexos.ver']);
  await assert.rejects(semVerModulo.Plataforma.anexos.enviar({ modulo: 'nucleo', tabela: 'pessoas', registroId: 'p1', arquivo: FOTO }), /não pode enviar/);
  assert.deepEqual((await semVerModulo.Plataforma.anexos.listar('frota', 'equipamentos', 'q1')).length, 0);
  for (const caso of [semPermissao, semRede, desligado, invalido, semVerModulo]) {
    assert.equal(caso.db.chamadas.length, 0);
  }
});

test('notificações: marca as lidas e conta as não lidas', async () => {
  const { Plataforma } = abrir([], {
    notificacoes: [
      { id: 'n1', titulo: 'A', criado_em: '2026-12-01T10:00:00Z' },
      { id: 'n2', titulo: 'B', criado_em: '2026-12-02T10:00:00Z' }
    ],
    notificacoes_lidas: [{ notificacao_id: 'n1' }]
  });
  const lista = await Plataforma.notificacoes.listar();
  assert.deepEqual(lista.map((a) => [a.id, a.lida]), [['n1', true], ['n2', false]]);
  assert.equal(Plataforma.notificacoes.contarNaoLidas(lista), 1);
});

test('notificações: só as marcações dos avisos listados contam (a tabela de lidas cresce)', async () => {
  const lidas = Array.from({ length: 1500 }, (_, i) => ({ notificacao_id: `velho-${i}` }));
  lidas.push({ notificacao_id: 'n2' });
  const { Plataforma } = abrir([], {
    notificacoes: [{ id: 'n1', titulo: 'A' }, { id: 'n2', titulo: 'B' }],
    notificacoes_lidas: lidas
  });
  const lista = await Plataforma.notificacoes.listar();
  assert.deepEqual(lista.map((a) => [a.id, a.lida]), [['n1', false], ['n2', true]]);
});

test('notificações: enviar sem argumento dá a mensagem certa', async () => {
  const { Plataforma } = abrir(['nucleo.notificacoes.enviar']);
  await assert.rejects(Plataforma.notificacoes.enviar(/** @type {any} */ (undefined)), /título/);
});

test('notificações: enviar exige permissão, um destino e chama a RPC notificar', async () => {
  const sem = abrir([]);
  await assert.rejects(sem.Plataforma.notificacoes.enviar({ modulo: 'nucleo', titulo: 'x', paraCargo: 'pcm' }), /não pode enviar/);

  const { Plataforma, db } = abrir(['nucleo.notificacoes.enviar']);
  await assert.rejects(Plataforma.notificacoes.enviar({ modulo: 'nucleo', titulo: 'x' }), /pessoa ou um cargo/);
  await assert.rejects(Plataforma.notificacoes.enviar({ modulo: 'nucleo', titulo: ' ', paraCargo: 'pcm' }), /título/);
  await Plataforma.notificacoes.enviar({ modulo: 'nucleo', titulo: 'Conferir', paraCargo: 'pcm' });
  const rpc = db.chamadas.find((c) => c.op === 'rpc');
  assert.equal(rpc.nome, 'notificar');
  assert.equal(rpc.args.p_para_cargo, 'pcm');
  assert.equal(rpc.args.p_para_perfil, null);
});

test('marcar como lida sem rede avisa e não grava', async () => {
  const { Plataforma, sandbox, db } = abrir([]);
  sandbox.navigator = { onLine: false };
  await assert.rejects(Plataforma.notificacoes.marcarLida('n1'), /internet/);
  assert.equal(db.chamadas.length, 0);
});

test('sininho: mostra o número de não lidas e esconde o painel até abrir', async () => {
  const { Plataforma } = abrir([], {
    notificacoes: [{ id: 'n1', titulo: '<b>Novo</b>', texto: '<img src=x onerror=1>', criado_em: '2026-12-02T10:00:00Z' }],
    notificacoes_lidas: []
  });
  /** @type {any} */
  let aoClicar = null;
  const el = { innerHTML: '', addEventListener(/** @type {string} */ _tipo, /** @type {any} */ fn) { aoClicar = fn; } };
  await Plataforma.notificacoes.iniciarSininho(el);
  assert.match(el.innerHTML, /fa-bell/);
  assert.match(el.innerHTML, />1</);
  assert.doesNotMatch(el.innerHTML, /data-sino="painel"/);
  // Abre o painel: título e texto do aviso saem escapados.
  await aoClicar({ target: { closest: () => ({ getAttribute: () => 'abrir' }) } });
  assert.match(el.innerHTML, /data-sino="painel"/);
  assert.match(el.innerHTML, /&lt;b&gt;Novo&lt;\/b&gt;/);
  assert.doesNotMatch(el.innerHTML, /<b>Novo/);
  assert.doesNotMatch(el.innerHTML, /<img/);
  Plataforma.notificacoes.pararSininho();
  assert.equal(el.innerHTML, '');
});

test('dia útil: fim de semana e feriado da empresa ou do local não contam', async () => {
  const { Plataforma } = abrir([], {
    feriados: [
      { id: 'f1', data: '2026-12-25', nome: 'Natal', local_id: null, ativo: true },
      { id: 'f2', data: '2026-12-24', nome: 'Só na filial', local_id: 'L2', ativo: true },
      { id: 'f3', data: '2026-12-23', nome: 'Inativo', local_id: null, ativo: false }
    ]
  });
  const c = Plataforma.calendario;
  assert.equal(await c.diaUtil('2026-12-25'), false);
  assert.equal(await c.diaUtil('2026-12-26'), false);
  assert.equal(await c.diaUtil('2026-12-27'), false);
  assert.equal(await c.diaUtil('2026-12-23'), true);
  assert.equal(await c.diaUtil('2026-12-24'), true);
  assert.equal(await c.diaUtil('2026-12-24', 'L1'), true);
  assert.equal(await c.diaUtil('2026-12-24', 'L2'), false);
  assert.equal(c.ehDiaUtil('data ruim', []), false);
  assert.equal(c.ehDiaUtil('2026-02-31', []), false);
  assert.equal(c.ehDiaUtil('2026-13-45', []), false);
});

test('serviços do núcleo pelo ctx: nucleo.anexos, nucleo.notificacoes e nucleo.calendario', () => {
  const { Plataforma } = abrir([]);
  const impl = Plataforma.modulos.implementacao('nucleo');
  assert.equal(impl.servicos['nucleo.anexos'](), Plataforma.anexos);
  assert.equal(impl.servicos['nucleo.notificacoes'](), Plataforma.notificacoes);
  assert.equal(impl.servicos['nucleo.calendario'](), Plataforma.calendario);
});
