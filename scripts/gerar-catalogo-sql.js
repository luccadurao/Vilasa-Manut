'use strict';

// ============================================================================
// GERA O CATÁLOGO DO BANCO A PARTIR DOS MANIFESTOS
// modulos, permissoes e cargo_permissoes padrão saem daqui, nunca à mão.
//
//   node scripts/gerar-catalogo-sql.js            imprime o bloco
//   node scripts/gerar-catalogo-sql.js --conferir confere o último bloco das migrações
//
// Mudou permissão, cargo padrão, nome, categoria, versão ou dependência de um
// módulo? Gere o bloco e cole numa migração NOVA, entre as linhas
// "-- <<catalogo-gerado>>" e "-- <<fim-catalogo-gerado>>". O validador confere
// que o último bloco das migrações é igual ao que os manifestos geram.
// ============================================================================

const fs = require('fs');
const path = require('path');
const { carregarPlataforma } = require('./carregar-sandbox');

const INICIO = '-- <<catalogo-gerado>>';
const FIM = '-- <<fim-catalogo-gerado>>';

/**
 * @param {unknown} v
 */
function lit(v) {
  return `'${String(v == null ? '' : v).replace(/'/g, "''")}'`;
}

/**
 * @param {string[]} lista
 */
function arrayTexto(lista) {
  return `ARRAY[${lista.map(lit).join(', ')}]::text[]`;
}

/**
 * Bloco SQL idempotente, sempre igual para os mesmos manifestos.
 * @param {any[]} manifestos
 * @returns {string}
 */
function gerarCatalogoSql(manifestos) {
  const mods = manifestos.filter((m) => m && m.id).slice().sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const linhasModulos = mods.map((m) => {
    const depende = Object.keys(m.depende || {}).sort();
    return `  (${lit(m.id)}, ${lit(m.nome)}, ${lit(m.categoria)}, ${m.obrigatorio === true ? 'true' : 'false'}, ` +
      `${arrayTexto(depende)}, ${lit(m.versao)}, ${lit(m.estagio)})`;
  });

  /** @type {Array<[string, string, string]>} */
  const perms = [];
  for (const m of mods) {
    for (const [id, descricao] of Object.entries(m.permissoes || {})) perms.push([id, m.id, String(descricao)]);
  }
  perms.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));

  /** @type {Set<string>} */
  const pares = new Set();
  for (const m of mods) {
    for (const [cargo, lista] of Object.entries(m.cargos_padrao || {})) {
      for (const pid of lista || []) pares.add(`${cargo}|${pid}`);
    }
  }
  const paresOrdenados = [...pares].sort().map((p) => p.split('|'));

  return [
    INICIO,
    '-- Gerado por scripts/gerar-catalogo-sql.js a partir dos manifestos. Não edite à mão.',
    '-- Fotografa as permissões que já existiam, para saber quais são novas.',
    'DROP TABLE IF EXISTS pg_temp.catalogo_permissoes_antes;',
    'CREATE TEMP TABLE catalogo_permissoes_antes ON COMMIT DROP AS SELECT id FROM public.permissoes;',
    '',
    'INSERT INTO public.modulos (id, nome, categoria, obrigatorio, depende, versao_atual, estagio) VALUES',
    linhasModulos.join(',\n'),
    'ON CONFLICT (id) DO UPDATE SET',
    '  nome = EXCLUDED.nome,',
    '  categoria = EXCLUDED.categoria,',
    '  obrigatorio = EXCLUDED.obrigatorio,',
    '  depende = EXCLUDED.depende,',
    '  versao_atual = EXCLUDED.versao_atual,',
    '  estagio = EXCLUDED.estagio;',
    '',
    'INSERT INTO public.permissoes (id, modulo_id, descricao) VALUES',
    perms.map(([id, mod, desc]) => `  (${lit(id)}, ${lit(mod)}, ${lit(desc)})`).join(',\n'),
    'ON CONFLICT (id) DO UPDATE SET modulo_id = EXCLUDED.modulo_id, descricao = EXCLUDED.descricao;',
    '',
    '-- Cargos padrão: o par entra só se a permissão é nova (não existia antes',
    '-- deste bloco) ou se o cargo ainda não tem par nenhum (cargo recém-criado).',
    '-- Par que a empresa tirou de propósito não volta numa migração futura.',
    'INSERT INTO public.cargo_permissoes (empresa_id, cargo_codigo, permissao_id)',
    'SELECT c.empresa_id, v.cargo, v.permissao',
    'FROM (VALUES',
    paresOrdenados.map(([cargo, pid]) => `  (${lit(cargo)}, ${lit(pid)})`).join(',\n'),
    ') AS v(cargo, permissao)',
    'JOIN public.cargos c ON c.codigo = v.cargo',
    'WHERE v.permissao NOT IN (SELECT id FROM pg_temp.catalogo_permissoes_antes)',
    '   OR NOT EXISTS (',
    '     SELECT 1 FROM public.cargo_permissoes x',
    '     WHERE x.empresa_id = c.empresa_id AND x.cargo_codigo = c.codigo',
    '   )',
    'ON CONFLICT (empresa_id, cargo_codigo, permissao_id) DO NOTHING;',
    '',
    'DROP TABLE IF EXISTS pg_temp.catalogo_permissoes_antes;',
    FIM
  ].join('\n');
}

/**
 * Último bloco gerado nas migrações, em ordem de número.
 * @param {string} raiz
 * @returns {{ arquivo: string, bloco: string } | null}
 */
function ultimoBlocoDasMigracoes(raiz) {
  const pasta = path.join(raiz, 'banco', 'migracoes');
  const arquivos = fs.readdirSync(pasta).filter((n) => /^\d{4}_.*\.sql$/.test(n)).sort();
  /** @type {{ arquivo: string, bloco: string } | null} */
  let achado = null;
  for (const nome of arquivos) {
    const texto = fs.readFileSync(path.join(pasta, nome), 'utf8');
    const i = texto.lastIndexOf(INICIO);
    const j = texto.lastIndexOf(FIM);
    if (i >= 0 && j > i) achado = { arquivo: nome, bloco: texto.slice(i, j + FIM.length) };
  }
  return achado;
}

/**
 * @param {string} raiz
 * @returns {string[]}
 */
function conferirCatalogo(raiz) {
  const { Plataforma } = carregarPlataforma(raiz);
  const esperado = gerarCatalogoSql(Plataforma.modulos.lista());
  const achado = ultimoBlocoDasMigracoes(raiz);
  if (!achado) return ['Catálogo SQL: nenhuma migração tem o bloco gerado (rode node scripts/gerar-catalogo-sql.js).'];
  if (achado.bloco.replace(/\r\n/g, '\n') !== esperado) {
    return [`Catálogo SQL: o bloco gerado de ${achado.arquivo} não bate com os manifestos. ` +
      'Rode node scripts/gerar-catalogo-sql.js e cole o resultado numa migração nova.'];
  }
  return [];
}

if (require.main === module) {
  const raiz = path.resolve(__dirname, '..');
  if (process.argv.includes('--conferir')) {
    const erros = conferirCatalogo(raiz);
    for (const e of erros) console.error(e);
    if (erros.length) process.exit(1);
    console.log('Catálogo ok.');
  } else {
    const { Plataforma } = carregarPlataforma(raiz);
    process.stdout.write(gerarCatalogoSql(Plataforma.modulos.lista()) + '\n');
  }
}

module.exports = { gerarCatalogoSql, ultimoBlocoDasMigracoes, conferirCatalogo, INICIO, FIM };
