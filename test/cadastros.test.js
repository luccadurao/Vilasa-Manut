'use strict';

// Fase 4b-1: cadastros comuns do núcleo (pessoas, parceiros, centros de custo,
// unidades). Leitura pelo cache, gravação só com rede e com permissão.

const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { carregarPlataforma } = require('../scripts/carregar-sandbox');

const raiz = path.resolve(__dirname, '..');

/**
 * Banco falso que registra o que foi pedido.
 * @param {Record<string, any[]>} tabelas
 */
function bancoFalso(tabelas) {
  /** @type {any[]} */
  const gravacoes = [];
  return {
    gravacoes,
    from(tabela) {
      const consulta = {
        select() { return consulta; },
        order() {
          const todas = (tabelas[tabela] || []).slice();
          const r = Promise.resolve({ data: todas, error: null });
          return Object.assign(r, { range: (de, ate) => Promise.resolve({ data: todas.slice(de, ate + 1), error: null }) });
        },
        insert(linhas) {
          gravacoes.push({ tabela, op: 'insert', linhas });
          return { select: () => ({ maybeSingle: () => Promise.resolve({ data: linhas[0], error: null }) }) };
        },
        update(dados) {
          return {
            eq(col, val) {
              gravacoes.push({ tabela, op: 'update', dados, [col]: val });
              return { select: () => ({ maybeSingle: () => Promise.resolve({ data: dados, error: null }) }) };
            }
          };
        }
      };
      return consulta;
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
  sandbox.usuarioLogado = { id: 'u', cargos_lista: ['x'], permissoes, empresa: { id: 'E1' } };
  const impl = Plataforma.modulos.implementacao('nucleo');
  return { Plataforma, sandbox, db, impl };
}

test('o núcleo declara a tela Cadastros e as permissões, e entrega a função', () => {
  const { Plataforma, impl } = abrir([]);
  const nucleo = Plataforma.modulos.lista().find((m) => m.id === 'nucleo');
  assert.equal(nucleo.telas[0].id, 'cadastros');
  assert.equal(nucleo.telas[0].permissao, 'nucleo.cadastros.ver');
  assert.ok(nucleo.permissoes['nucleo.cadastros.editar']);
  assert.equal(typeof impl.telas.abrirCadastros, 'function');
  assert.equal(Plataforma.resolverFuncao('abrirCadastros', 'nucleo'), impl.telas.abrirCadastros);
});

test('sem nucleo.cadastros.ver a tela recusa abrir', async () => {
  const { impl } = abrir([]);
  await assert.rejects(() => impl.telas.abrirCadastros(), /não pode ver/);
});

test('serviço nucleo.pessoas devolve só as ativas', async () => {
  const { impl } = abrir(['nucleo.cadastros.ver'], {
    pessoas: [{ id: '1', nome: 'ANA', ativo: true }, { id: '2', nome: 'BIA', ativo: false }]
  });
  const lista = await impl.servicos['nucleo.pessoas']();
  assert.equal(JSON.stringify(lista.map((p) => p.nome)), '["ANA"]');
});

test('gravar exige editar e rede; documento é guardado só com dígitos', async () => {
  const { sandbox, db, Plataforma } = abrir(['nucleo.cadastros.ver']);
  const gravar = Plataforma.cadastros.gravar;
  await assert.rejects(() => gravar('pessoas', { nome: 'X' }, null), /não pode editar/);
  sandbox.usuarioLogado.permissoes = ['nucleo.cadastros.ver', 'nucleo.cadastros.editar'];
  sandbox.navigator.onLine = false;
  await assert.rejects(() => gravar('pessoas', { nome: 'X' }, null), /precisa de internet/);
  sandbox.navigator.onLine = true;
  const { registro, erros } = Plataforma.cadastros.montarRegistro('pessoas', { nome: ' Ana ', documento: '123.456.789-09', email: 'x' }, []);
  assert.equal(erros.some((e) => /E-mail inválido/.test(e)), true);
  assert.equal(registro.documento, '12345678909');
  assert.equal(registro.nome, 'Ana');
  await gravar('pessoas', { nome: 'Ana' }, null);
  await gravar('pessoas', { ativo: false }, '9');
  assert.equal(db.gravacoes[0].op, 'insert');
  assert.equal(db.gravacoes[1].op, 'update');
  assert.equal(db.gravacoes[1].id, '9');
});

test('parceiro precisa de tipo; extras obrigatórios, número e lista', () => {
  const { Plataforma } = abrir(['nucleo.cadastros.editar']);
  const montar = Plataforma.cadastros.montarRegistro;
  let r = montar('parceiros', { nome: 'P', tipos: ['invalido'] }, []);
  assert.equal(r.erros.some((e) => /ao menos um tipo/.test(e)), true);
  r = montar('parceiros', { nome: 'P', tipos: ['cliente', 'fornecedor'] }, []);
  assert.equal(JSON.stringify(r.registro.tipos), '["cliente","fornecedor"]');
  const extras = [
    { chave: 'cnh', rotulo: 'CNH', tipo: 'texto', obrigatorio: true },
    { chave: 'salario', rotulo: 'Salário', tipo: 'numero' },
    { chave: 'turno', rotulo: 'Turno', tipo: 'lista', opcoes: ['A', 'B'] }
  ];
  r = montar('pessoas', { nome: 'N', 'extras.salario': '10,5', 'extras.turno': 'C' }, extras);
  assert.equal(r.erros.some((e) => /Preencha CNH/.test(e)), true);
  assert.equal(r.erros.some((e) => /Turno: escolha/.test(e)), true);
  assert.equal(r.registro.extras.salario, 10.5);
  r = montar('pessoas', { nome: 'N', 'extras.cnh': 'AB', 'extras.turno': 'B' }, extras);
  assert.equal(r.erros.length, 0);
  assert.equal(JSON.stringify(r.registro.extras), '{"cnh":"AB","turno":"B"}');
});

test('termos dos cadastros têm padrão genérico e a empresa pode renomear', () => {
  const { Plataforma, sandbox } = abrir([]);
  assert.equal(Plataforma.termo('pessoa.plural'), 'Pessoas');
  sandbox.usuarioLogado.empresa.termos = { 'pessoa.plural': 'Colaboradores' };
  assert.equal(Plataforma.termo('pessoa.plural'), 'Colaboradores');
});

test('alteração barrada em silêncio pelo banco (0 linhas) não diz "Salvo"', async () => {
  const { sandbox, Plataforma } = abrir(['nucleo.cadastros.ver', 'nucleo.cadastros.editar']);
  sandbox.db = { from: () => ({ update: () => ({ eq: () => ({ select: () => ({ maybeSingle: () => Promise.resolve({ data: null, error: null }) }) }) }) }) };
  await assert.rejects(() => Plataforma.cadastros.gravar('pessoas', { ativo: false }, '9'), /Nada foi gravado/);
});

test('lista paginada passa de 1000 linhas', async () => {
  const muitas = Array.from({ length: 2500 }, (_, i) => ({ id: String(i), nome: 'P' + i, ativo: true }));
  const { impl } = abrir(['nucleo.cadastros.ver'], { pessoas: muitas });
  const lista = await impl.servicos['nucleo.pessoas']();
  assert.equal(lista.length, 2500);
});

test('feriados e turnos (0010): sem extras no feriado, dias de 0 a 6 e hora válida', () => {
  const { Plataforma } = abrir(['nucleo.cadastros.ver', 'nucleo.cadastros.editar']);
  const m = Plataforma.cadastros.montarRegistro;
  const feriado = m('feriados', { data: '2026-12-25', nome: ' Natal ', local_id: '' }, []);
  assert.equal(feriado.erros.length, 0, feriado.erros.join(" "));
  assert.deepEqual(JSON.parse(JSON.stringify(feriado.registro)), { data: '2026-12-25', nome: 'Natal', local_id: null });
  assert.match(m('feriados', { data: '25/12/2026', nome: 'X' }, []).erros.join(' '), /Data inválida/);

  const turno = m('turnos', { nome: 'Comercial', inicio: '07:00', fim: '17:00', dias: [5, 1, 1, 9] }, []);
  assert.equal(turno.erros.length, 0, turno.erros.join(" "));
  assert.deepEqual(Array.from(turno.registro.dias), [1, 5]);
  assert.deepEqual(JSON.parse(JSON.stringify(turno.registro.extras)), {});
  assert.match(m('turnos', { nome: 'X', inicio: '25:00', fim: '17:00', dias: [] }, []).erros.join(' '), /Início inválida.*dia|dia.*Início inválida/);
});

test('histórico: campos mudados pegam texto, lista e jsonb e ignoram as datas de controle', () => {
  const { Plataforma } = abrir(['nucleo.auditoria.ver']);
  const mudou = Plataforma.cadastros.camposMudados(
    { nome: 'A', tipos: ['cliente'], extras: { a: 1 }, atualizado_em: '1', criado_em: '1', igual: 3 },
    { nome: 'B', tipos: ['cliente', 'fornecedor'], extras: { a: 2 }, atualizado_em: '2', criado_em: '2', igual: 3 }
  );
  assert.deepEqual(Array.from(mudou).sort(), ['extras', 'nome', 'tipos']);
  assert.equal(Plataforma.cadastros.camposMudados(null, { nome: 'X' }).length, 1);
});
