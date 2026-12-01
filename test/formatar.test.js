'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { carregarPlataforma } = require('../scripts/carregar-sandbox');

const raiz = path.resolve(__dirname, '..');

/** Espaço comum (U+00A0/U+202F) do Intl vira espaço normal para comparar. */
const limpo = (/** @type {string} */ s) => s.replace(/[  ]/g, ' ');

test('sem empresa, vale pt-BR, BRL e o fuso de São Paulo', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const f = Plataforma.formatar;
  assert.equal(limpo(f.moeda(1234.5, null)), 'R$ 1.234,50');
  assert.equal(f.numero(1234.567, 1, null), '1.234,6');
  assert.equal(f.data('2026-03-05', null), '05/03/2026');
  assert.equal(f.dataHora('2026-03-05T15:30:00Z', null), '05/03/2026, 12:30');
  assert.equal(f.hora('2026-03-05T15:30:00Z', null), '12:30');
});

test('outra empresa: locale, moeda e fuso dela', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const u = { empresa: { locale: 'en-US', moeda: 'usd', fuso: 'America/New_York' } };
  assert.equal(Plataforma.formatar.moeda(1234.5, u), '$1,234.50');
  assert.equal(Plataforma.formatar.data('2026-03-05', u), '03/05/2026');
  assert.equal(limpo(Plataforma.formatar.hora('2026-03-05T15:30:00Z', u)), '10:30 AM');
});

test('cadastro regional inválido cai no padrão em vez de quebrar a tela', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const u = { empresa: { locale: '??', moeda: 'XX', fuso: 'Lua/Base' } };
  assert.deepEqual(JSON.parse(JSON.stringify(Plataforma.formatar.regional(u))), { locale: 'pt-BR', moeda: 'BRL', fuso: 'America/Sao_Paulo' });
});

test('vazio vira travessão; CPF e CNPJ com máscara', () => {
  const { Plataforma } = carregarPlataforma(raiz);
  const f = Plataforma.formatar;
  for (const v of [null, undefined, '', 'abc']) assert.equal(f.moeda(v, null), '—');
  assert.equal(f.data('não é data', null), '—');
  assert.equal(f.documento('12345678909'), '123.456.789-09');
  assert.equal(f.documento('12.345.678/0001-95'), '12.345.678/0001-95');
  assert.equal(f.documento('11222333000181'), '11.222.333/0001-81');
  assert.equal(f.documento('ABC-1'), 'ABC-1');
});

test('util: esc e paginar', async () => {
  const { Plataforma } = carregarPlataforma(raiz);
  assert.equal(Plataforma.util.esc('<a href="x">\'&'), '&lt;a href=&quot;x&quot;&gt;&#39;&amp;');
  const linhas = Array.from({ length: 5 }, (_, i) => i);
  const pedidos = [];
  const todas = await Plataforma.util.paginar((de, ate) => {
    pedidos.push([de, ate]);
    return Promise.resolve({ data: linhas.slice(de, ate + 1), error: null });
  }, 2);
  assert.equal(JSON.stringify(todas), JSON.stringify(linhas));
  assert.equal(JSON.stringify(pedidos), JSON.stringify([[0, 1], [2, 3], [4, 5]]));
  await assert.rejects(() => Plataforma.util.paginar(() => Promise.resolve({ data: null, error: { message: 'falhou' } })), /falhou/);
});

test('contexto completo e ctx.formatar', () => {
  const { Plataforma, sandbox } = carregarPlataforma(raiz);
  assert.equal(Plataforma.contexto.empresa, null);
  sandbox.usuarioLogado = {
    id: '1', empresa_id: 'E1', empresa: { id: 'E1', nome: 'X', moeda: 'EUR' },
    locais_permitidos: ['L1'], modulos: [{ id: 'os' }, 'frota']
  };
  const e = Plataforma.contexto.empresa;
  assert.equal(e.moeda, 'EUR');
  assert.equal(e.locale, 'pt-BR');
  assert.equal(Object.isFrozen(e), true);
  assert.equal(JSON.stringify(Plataforma.contexto.local.permitidos), '["L1"]');
  assert.equal(JSON.stringify(Plataforma.contexto.modulos), '["os","frota"]');
  const ctx = Plataforma.modulos.criarCtx(Plataforma.modulos.lista().find((m) => m.id === 'os'));
  assert.equal(typeof ctx.formatar.moeda, 'function');
  assert.equal(JSON.stringify(ctx.contexto.modulos), '["os","frota"]');
});
