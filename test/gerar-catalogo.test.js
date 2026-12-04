'use strict';

// Fase 4: o catálogo do banco sai dos manifestos, e nenhum cargo passa
// direto pelo nome no núcleo nem no core.js.

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { carregarPlataforma } = require('../scripts/carregar-sandbox');
const {
  gerarCatalogoSql, gerarDonosSql, conferirCatalogo, conferirIsolarTabela, ultimoBlocoDasMigracoes,
  INICIO_DONOS, FIM_DONOS
} = require('../scripts/gerar-catalogo-sql');

const raiz = path.resolve(__dirname, '..');

test('o catálogo gerado é sempre o mesmo e a última migração o traz', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const a = gerarCatalogoSql(Plataforma.modulos.lista());
  const b = gerarCatalogoSql(Plataforma.modulos.lista().slice().reverse());
  assert.equal(a, b);
  assert.deepEqual(conferirCatalogo(raiz), []);
  const ultimo = ultimoBlocoDasMigracoes(raiz);
  assert.ok(ultimo && /^\d{4}_/.test(ultimo.arquivo));
  assert.match(a, /\('nucleo\.todos_locais', 'nucleo', /);
  assert.match(a, /ON CONFLICT \(empresa_id, cargo_codigo, permissao_id\) DO NOTHING;/);
});

test('mudar uma permissão no manifesto exige um bloco novo', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const lista = Plataforma.modulos.lista().map((m) => Object.assign({}, m));
  const os = lista.find((m) => m.id === 'os');
  os.permissoes = Object.assign({}, os.permissoes, { 'os.nova': 'Nova' });
  const novo = gerarCatalogoSql(lista);
  const atual = /** @type {any} */ (ultimoBlocoDasMigracoes(raiz)).bloco;
  assert.notEqual(novo, atual);
  assert.match(novo, /\('os\.nova', 'os', 'Nova'\)/);
});

test('fase 5: o dono de cada tabela sai de manifesto.tabelas e a última migração o traz', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const a = gerarDonosSql(Plataforma.modulos.lista());
  assert.equal(a, gerarDonosSql(Plataforma.modulos.lista().slice().reverse()));
  const ultimo = ultimoBlocoDasMigracoes(raiz, INICIO_DONOS, FIM_DONOS);
  assert.ok(ultimo, 'nenhuma migração traz o bloco de donos');
  assert.equal(ultimo.bloco, a);
  assert.match(a, /\('ordens_servico', 'os'\)/);
  assert.match(a, /\('diario_horimetro', 'frota'\)/);
  assert.match(a, /\('equipamentos', 'nucleo'\)/);
});

test('fase 5: tabela nova num manifesto exige um bloco de donos novo', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const lista = Plataforma.modulos.lista().map((m) => Object.assign({}, m));
  const diesel = lista.find((m) => m.id === 'diesel');
  diesel.tabelas = [...diesel.tabelas, 'diesel_novidade'];
  const novo = gerarDonosSql(lista);
  assert.notEqual(novo, /** @type {any} */ (ultimoBlocoDasMigracoes(raiz, INICIO_DONOS, FIM_DONOS)).bloco);
  assert.match(novo, /\('diesel_novidade', 'diesel'\)/);
});

test('fase 5: app.isolar_tabela com dono diferente do manifesto é recusado', () => {
  const tmp = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'isolar-'));
  fs.mkdirSync(path.join(tmp, 'banco', 'migracoes'), { recursive: true });
  fs.writeFileSync(path.join(tmp, 'banco', 'migracoes', '0099_x.sql'),
    "SELECT app.isolar_tabela('public.diesel_tanques', 'os');\nSELECT app.isolar_tabela('public.ordens_servico', 'os');\n");
  const manifestos = [{ id: 'os', tabelas: ['ordens_servico'] }, { id: 'diesel', tabelas: ['diesel_tanques'] }];
  const erros = conferirIsolarTabela(tmp, manifestos);
  assert.equal(erros.length, 1);
  assert.match(erros[0], /diesel_tanques pelo módulo os/);
  fs.rmSync(tmp, { recursive: true, force: true });
});

test('texto com aspas vira literal SQL seguro', () => {
  const sql = gerarCatalogoSql([{
    id: 'x', nome: "D'Ávila", categoria: 'comercial', versao: '1.0.0', estagio: 'beta', obrigatorio: false,
    depende: { nucleo: '^1.0.0' }, permissoes: { 'x.ver': "Ver o 'x'" }, cargos_padrao: { vendedor: ['x.ver'] }
  }]);
  assert.match(sql, /'D''Ávila'/);
  assert.match(sql, /'Ver o ''x'''/);
  assert.match(sql, /\('vendedor', 'x\.ver'\)/);
});

test('núcleo e core.js não decidem acesso pelo nome do cargo', () => {
  const arquivos = ['core.js', ...fs.readdirSync(path.join(raiz, 'nucleo')).filter((n) => n.endsWith('.js')).map((n) => `nucleo/${n}`)];
  for (const rel of arquivos) {
    // Exceção conhecida: a lista de executantes da OS (regra do módulo os, que
    // ainda vive no core.js) sai quando o módulo migrar para o contrato v2.
    const texto = fs.readFileSync(path.join(raiz, rel), 'utf8')
      .replace(/function obterApenasMecanicosExecutantes[\s\S]*?\n}\n/, '');
    assert.equal(/MATRIZ_PERMISSOES_CARGOS/.test(texto), false, rel);
    assert.equal(/includes\('(admin|engenheiro|gestor|pcm|mecanico|almoxarife|encarregado)'\)/.test(texto), false, rel);
    assert.equal(/===\s*'(admin|engenheiro|gestor|pcm)'/.test(texto), false, rel);
  }
});

test('sem lista do banco, o admin só tem o que os cargos_padrao dão', () => {
  const { Plataforma } = carregarPlataforma(raiz, { manifestos: false });
  Plataforma.modulos.registrar({
    id: 'vendas', nome: 'Vendas', versao: '1.0.0', categoria: 'comercial', estagio: 'beta', obrigatorio: false,
    depende: { nucleo: '^1.0.0' }, scripts: [], tabelas: [], permissoes: { 'vendas.ver': 'Ver' }
  });
  assert.equal(Plataforma.permissoes.pode('vendas.ver', { cargos_lista: ['admin'] }), false);
  assert.equal(Plataforma.permissoes.pode('vendas.ver', { cargos_lista: ['admin'], permissoes: ['vendas.ver'] }), true);
  assert.equal(Plataforma.permissoes.pode('nucleo.todos_locais', { cargos_lista: ['gestor'] }), true);
  assert.equal(Plataforma.permissoes.pode('nucleo.todos_locais', { cargos_lista: ['pcm'] }), false);
});
