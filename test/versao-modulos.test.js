'use strict';

// Fase 6: versão de cada módulo no banco × no app, assinatura das migrações
// pelo conteúdo e a tela "Módulos" do operador da plataforma.

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { carregarPlataforma } = require('../scripts/carregar-sandbox');
const {
  gerarChecksumsSql, conferirChecksums, versaoDoCatalogo, md5DaMigracao, INICIO_CHECKSUMS, FIM_CHECKSUMS
} = require('../scripts/gerar-catalogo-sql');

const raiz = path.resolve(__dirname, '..');

function base(id, extra = {}) {
  return {
    id,
    nome: id.toUpperCase(),
    versao: '1.2.3',
    categoria: 'manutencao',
    estagio: 'estavel',
    obrigatorio: false,
    depende: {},
    scripts: [],
    permissoes: { [`${id}.ver`]: 'ver' },
    telas: [{ id, rotulo: id, icone: 'fa-circle', ordem: 10, permissao: `${id}.ver`, abrir: 'abrir', titulo_relatorio: id }],
    ...extra
  };
}

// ---------------------------------------------------------------- resolvedor

test('versão do banco: igual ou app mais velho carrega; app mais novo ou outro principal bloqueia', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const lista = [base('a'), base('b'), base('c'), base('d'), base('e'), base('f')];
  const r = Plataforma.modulos.resolver({
    ativos: ['a', 'b', 'c', 'd', 'e', 'f'],
    versoesBanco: { a: '1.2.0', b: '1.3.0', c: '1.1.0', d: '2.0.0', e: '0.9.0' }
  }, lista);
  const bloqueados = Object.fromEntries(r.bloqueados.map((b) => [b.id, b.motivo]));
  // a: mesmo major.minor (o patch é correção só de tela); b: banco mais novo;
  // f: banco sem versão (antes da 0012) carrega como antes.
  for (const id of ['a', 'b', 'f']) assert.ok(r.ativos.includes(id), id);
  assert.match(bloqueados.c, /C do app \(1\.2\) é mais novo que o banco \(1\.1\): falta aplicar a migração/);
  assert.match(bloqueados.d, /não combina com o banco \(2\.0\).*recarregue a página/);
  assert.match(bloqueados.e, /não combina com o banco \(0\.9\).*falta aplicar a migração dele/);
});

test('quem depende de módulo bloqueado pela versão cai junto', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const lista = [base('a'), base('b', { depende: { a: '^1.0.0' } })];
  const r = Plataforma.modulos.resolver({ ativos: ['a', 'b'], versoesBanco: { a: '1.1.0' } }, lista);
  assert.equal(JSON.stringify(r.bloqueados.map((b) => b.id).sort()), JSON.stringify(['a', 'b']));
});

test('a sessão leva a versão do banco e o operador até o resolvedor', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const perfil = {
    id: 'p', nome: 'X', cargos_lista: ['admin'], permissoes: [], operador_plataforma: true,
    modulos: [{ id: 'os', ativo: true, versao_banco: '1.0.0' }, { id: 'frota', ativo: true }]
  };
  const armazenamento = new Map();
  const ls = { getItem: (k) => armazenamento.get(k) ?? null, setItem: (k, v) => armazenamento.set(k, v), removeItem: (k) => armazenamento.delete(k) };
  const sessao = Plataforma.sessao.gravar(ls, perfil);
  const usuario = Plataforma.sessao.usuarioDe(sessao);
  assert.equal(usuario.operador_plataforma, true);
  const contrato = Plataforma.sessao.contratoDe(usuario);
  assert.deepEqual(JSON.parse(JSON.stringify(contrato.versoesBanco)), { os: '1.0.0' });
  const comum = Plataforma.sessao.usuarioDe(Plataforma.sessao.gravar(ls, { ...perfil, operador_plataforma: 'sim' }));
  assert.equal(comum.operador_plataforma, false);
});

// ---------------------------------------------------------------- catálogo e assinaturas

test('o catálogo grava major.minor.0 (correção só de tela não pede migração)', () => {
  assert.equal(versaoDoCatalogo('1.4.7'), '1.4.0');
  assert.equal(versaoDoCatalogo('2.0.0'), '2.0.0');
  assert.equal(versaoDoCatalogo('x'), 'x');
});

test('o bloco de assinaturas é determinístico e bate com as migrações do repositório', () => {
  const a = gerarChecksumsSql(raiz, '0012');
  assert.equal(a, gerarChecksumsSql(raiz, '0012'));
  assert.ok(a.startsWith(INICIO_CHECKSUMS) && a.endsWith(FIM_CHECKSUMS));
  assert.ok(a.includes(`('0011_isolamento.sql', '${md5DaMigracao(raiz, '0011_isolamento.sql')}')`));
  assert.ok(!a.includes('0012_'), 'a própria migração não entra no bloco');
  assert.deepEqual(conferirChecksums(raiz), []);
});

test('migração editada depois de aplicada é recusada pelo validador', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'checksums-'));
  try {
    const destino = path.join(tmp, 'banco', 'migracoes');
    fs.mkdirSync(destino, { recursive: true });
    for (const nome of fs.readdirSync(path.join(raiz, 'banco', 'migracoes'))) {
      if (/^\d{4}_.*\.sql$/.test(nome)) fs.copyFileSync(path.join(raiz, 'banco', 'migracoes', nome), path.join(destino, nome));
    }
    assert.deepEqual(conferirChecksums(tmp), []);
    fs.appendFileSync(path.join(destino, '0005_offline_qr.sql'), '\n-- editada\n');
    const erros = conferirChecksums(tmp);
    assert.equal(erros.length, 1);
    assert.match(erros[0], /0012_ciclo_modulos\.sql não bate com as migrações anteriores/);
    // Checkout com CRLF não muda a assinatura.
    const f = path.join(destino, '0004_locais_ativos.sql');
    const md5Lf = md5DaMigracao(tmp, '0004_locais_ativos.sql');
    fs.writeFileSync(f, fs.readFileSync(f, 'utf8').replace(/\n/g, '\r\n'));
    assert.equal(md5DaMigracao(tmp, '0004_locais_ativos.sql'), md5Lf);
    // Migração nova sem o bloco também é recusada.
    fs.writeFileSync(path.join(destino, '0099_teste.sql'), 'SELECT 1;\n');
    assert.ok(conferirChecksums(tmp).some((e) => /0099_teste\.sql não tem o bloco/.test(e)));
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

// ---------------------------------------------------------------- tela Módulos

function bancoFalso(respostas) {
  const chamadas = [];
  return {
    chamadas,
    rpc(nome, args) {
      chamadas.push({ nome, args });
      const r = respostas[nome];
      return Promise.resolve(typeof r === 'function' ? r(args) : r || { data: null, error: null });
    }
  };
}

function documentoFalso() {
  const sec = {
    id: 'sec-modulos', innerHTML: '', ouvintes: {},
    addEventListener(tipo, fn) { this.ouvintes[tipo] = fn; }
  };
  return { sec, doc: { getElementById: (id) => (id === 'sec-modulos' ? sec : null) } };
}

const LISTA = {
  modulos: [
    { id: 'admin', nome: 'Administração', obrigatorio: true, depende: [], versao_banco: '1.0.0', ativo: true },
    { id: 'diesel', nome: 'Diesel', obrigatorio: false, depende: ['frota'], versao_banco: '1.0.0', ativo: true },
    { id: 'frota', nome: 'Frota', obrigatorio: false, depende: [], versao_banco: '0.1.0', ativo: true }
  ],
  historico: [{ modulo: 'diesel', ativo_antes: false, ativo_depois: true, por: 'OPERADOR', em: '2026-12-01T10:00:00Z' }]
};

function abrirTela({ operador = true, online = true, respostas = {} } = {}) {
  const { Plataforma, sandbox } = carregarPlataforma(raiz);
  const db = bancoFalso({ plataforma_modulos: { data: LISTA, error: null }, ...respostas });
  const { sec, doc } = documentoFalso();
  sandbox.db = db;
  sandbox.document = doc;
  sandbox.navigator = { onLine: online };
  sandbox.usuarioLogado = { id: 'u', cargos_lista: ['admin'], permissoes: [], operador_plataforma: operador };
  const impl = Plataforma.modulos.implementacao('nucleo');
  return { Plataforma, sandbox, db, sec, impl };
}

test('a tela Módulos só aparece para o operador da plataforma', () => {
  const { Plataforma, sandbox } = abrirTela({ operador: false });
  const tela = Plataforma.telas.ordenadas().find((t) => t.id === 'modulos');
  assert.ok(tela && tela.operador === true && tela.moduloId === 'nucleo');
  assert.equal(Plataforma.permissoes.podeVerTela('modulos', sandbox.usuarioLogado), false);
  assert.equal(Plataforma.permissoes.podeVerTela('modulos', { ...sandbox.usuarioLogado, operador_plataforma: true }), true);
  assert.equal(Plataforma.permissoes.podeVerTela('modulos', null), false);
});

test('admin da empresa que não é operador não abre a tela', async () => {
  const { impl, db } = abrirTela({ operador: false });
  await assert.rejects(impl.telas.abrirModulos(), /Só o operador/);
  assert.equal(db.chamadas.length, 0);
});

test('a tela lista os módulos, a versão e o motivo de bloqueio, e o histórico', async () => {
  const { impl, sec } = abrirTela();
  await impl.telas.abrirModulos();
  assert.match(sec.innerHTML, /Administração/);
  assert.match(sec.innerHTML, /banco 0\.1\.0/);
  // A frota do app é 1.x e o banco diz 0.1: não combina.
  assert.match(sec.innerHTML, /Frota do app \(1\.\d+\) não combina com o banco \(0\.1\)/);
  assert.match(sec.innerHTML, /OPERADOR ligou <b>diesel<\/b>/);
  // Obrigatório ligado não tem botão ativo.
  assert.match(sec.innerHTML, /data-id="admin" disabled/);
});

test('desligar chama a RPC, relê o perfil e recarrega', async () => {
  let recarregou = false;
  const { sandbox, impl, sec, db } = abrirTela({
    respostas: {
      plataforma_definir_modulo: { data: { modulo: 'diesel', ativo: false }, error: null },
      meu_perfil: { data: { id: 'u', ativo: true, modulos: [] }, error: null }
    }
  });
  sandbox.confirm = () => true;
  sandbox.location = { reload() { recarregou = true; } };
  let perfilGravado = null;
  sandbox.guardarPerfilNaSessao = (p) => { perfilGravado = p; };
  await impl.telas.abrirModulos();
  await sec.ouvintes.click({ target: { closest: () => ({ disabled: false, getAttribute: (a) => (a === 'data-mod' ? 'alternar' : 'diesel') }) } });
  await new Promise((r) => setTimeout(r, 0));
  const definir = db.chamadas.find((c) => c.nome === 'plataforma_definir_modulo');
  assert.deepEqual(JSON.parse(JSON.stringify(definir.args)), { p_modulo: 'diesel', p_ativo: false });
  assert.ok(perfilGravado);
  assert.equal(recarregou, true);
});

test('erro de dependência do banco aparece na tela, sem o código', async () => {
  const { sandbox, impl, sec } = abrirTela({
    respostas: {
      plataforma_definir_modulo: { data: null, error: { message: 'VM409: o módulo frota não pode ser desligado: diesel dependem dele.' } }
    }
  });
  sandbox.confirm = () => true;
  await impl.telas.abrirModulos();
  await sec.ouvintes.click({ target: { closest: () => ({ disabled: false, getAttribute: (a) => (a === 'data-mod' ? 'alternar' : 'frota') }) } });
  await new Promise((r) => setTimeout(r, 0));
  assert.match(sec.innerHTML, /o módulo frota não pode ser desligado: diesel dependem dele\./);
  assert.doesNotMatch(sec.innerHTML, /VM409/);
});

test('sem rede a tela diz que precisa de internet e não chama o banco', async () => {
  const { impl, sec, db } = abrirTela({ online: false });
  await impl.telas.abrirModulos();
  assert.match(sec.innerHTML, /precisa de internet/);
  assert.equal(db.chamadas.length, 0);
});
