'use strict';

// ============================================================================
// GERA O CATÁLOGO DO BANCO A PARTIR DOS MANIFESTOS
// modulos, permissoes e cargo_permissoes padrão saem daqui, nunca à mão.
//
//   node scripts/gerar-catalogo-sql.js            imprime o bloco
//   node scripts/gerar-catalogo-sql.js --donos    imprime o bloco de donos das tabelas (só
//                                                 para refazer tudo; tabela nova usa
//                                                 app.isolar_tabela numa migração nova)
//   node scripts/gerar-catalogo-sql.js --checksums NNNN
//                                                 imprime o bloco de assinaturas (md5 do
//                                                 conteúdo) das migrações antes da NNNN
//   node scripts/gerar-catalogo-sql.js --conferir confere os últimos blocos das migrações
//
// Toda migração a partir da 0012 traz o bloco de assinaturas das anteriores,
// entre "-- <<checksums>>" e "-- <<fim-checksums>>". No banco, ele grava a
// assinatura de cada uma e para se alguma mudou depois de aplicada; aqui, o
// validador confere cada bloco com os arquivos (migração aplicada não muda).
//
// Mudou permissão, cargo padrão, nome, categoria, versão ou dependência de um
// módulo? Gere o bloco e cole numa migração NOVA, entre as linhas
// "-- <<catalogo-gerado>>" e "-- <<fim-catalogo-gerado>>". O validador confere
// que o último bloco das migrações é igual ao que os manifestos geram.
// ============================================================================

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { carregarPlataforma } = require('./carregar-sandbox');

const INICIO = '-- <<catalogo-gerado>>';
const FIM = '-- <<fim-catalogo-gerado>>';
const INICIO_DONOS = '-- <<donos-tabelas>>';
const FIM_DONOS = '-- <<fim-donos-tabelas>>';
const INICIO_CHECKSUMS = '-- <<checksums>>';
const FIM_CHECKSUMS = '-- <<fim-checksums>>';
/** A partir desta migração, todas trazem o bloco de assinaturas. */
const PRIMEIRA_COM_CHECKSUMS = '0012';

/**
 * Versão do catálogo: só major.minor (o último número é correção só de tela,
 * que não exige migração).
 * @param {unknown} versao
 * @returns {string}
 */
function versaoDoCatalogo(versao) {
  const m = /^(\d+)\.(\d+)\.\d+$/.exec(String(versao || '').trim());
  return m ? `${m[1]}.${m[2]}.0` : String(versao || '');
}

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
      `${arrayTexto(depende)}, ${lit(versaoDoCatalogo(m.versao))}, ${lit(m.estagio)})`;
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
 * Dono de cada tabela (manifesto.tabelas), para a política "isolamento" da
 * RLS: a tabela de um módulo só aparece com o módulo ligado na empresa.
 * Cria a tabela temporária donos_tabelas(tabela, dono), apagada no commit.
 * @param {any[]} manifestos
 * @returns {string}
 */
function gerarDonosSql(manifestos) {
  /** @type {Array<[string, string]>} */
  const pares = [];
  for (const m of manifestos.filter((x) => x && x.id)) {
    for (const t of m.tabelas || []) pares.push([String(t), m.id]);
  }
  pares.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  if (!pares.length) throw new Error('gerarDonosSql: nenhum manifesto declara tabelas.');
  return [
    INICIO_DONOS,
    '-- Gerado por scripts/gerar-catalogo-sql.js a partir de manifesto.tabelas. Não edite à mão.',
    'DROP TABLE IF EXISTS pg_temp.donos_tabelas;',
    'CREATE TEMP TABLE donos_tabelas (tabela text PRIMARY KEY, dono text NOT NULL) ON COMMIT DROP;',
    'INSERT INTO pg_temp.donos_tabelas (tabela, dono) VALUES',
    pares.map(([t, d]) => `  (${lit(t)}, ${lit(d)})`).join(',\n') + ';',
    FIM_DONOS
  ].join('\n');
}

/**
 * Arquivos de migração em ordem de número.
 * @param {string} raiz
 * @returns {string[]}
 */
function arquivosDeMigracao(raiz) {
  return fs.readdirSync(path.join(raiz, 'banco', 'migracoes')).filter((n) => /^\d{4}_.*\.sql$/.test(n)).sort();
}

/**
 * md5 do conteúdo do arquivo (texto em UTF-8, com quebras de linha LF).
 * @param {string} raiz
 * @param {string} nome
 * @returns {string}
 */
function md5DaMigracao(raiz, nome) {
  // Quebra de linha normalizada: um checkout com CRLF dá a mesma assinatura.
  const texto = fs.readFileSync(path.join(raiz, 'banco', 'migracoes', nome), 'utf8').replace(/\r\n/g, '\n');
  return crypto.createHash('md5').update(texto, 'utf8').digest('hex');
}

/**
 * Bloco de assinaturas das migrações antes de `numero`. No banco, para cada
 * uma: grava o md5 do conteúdo no lugar do antigo md5 do nome; registra a
 * 0000 e a 0001, que nunca foram registradas; e para se a assinatura gravada
 * for de conteúdo e diferente (migração editada depois de aplicada) ou se uma
 * migração do meio não estiver registrada.
 * @param {string} raiz
 * @param {string} numero quatro dígitos da migração que recebe o bloco
 * @returns {string}
 */
function gerarChecksumsSql(raiz, numero) {
  const anteriores = arquivosDeMigracao(raiz).filter((n) => n.slice(0, 4) < numero);
  if (!anteriores.length) throw new Error(`gerarChecksumsSql: nenhuma migração antes da ${numero}.`);
  return [
    INICIO_CHECKSUMS,
    '-- Gerado por scripts/gerar-catalogo-sql.js --checksums. Não edite à mão.',
    '-- Assinatura (md5 do conteúdo) de cada migração anterior a esta.',
    'DO $checksums$',
    'DECLARE',
    '  r record;',
    '  v_atual text;',
    'BEGIN',
    '  FOR r IN SELECT * FROM (VALUES',
    anteriores.map((n) => `    (${lit(n)}, ${lit(md5DaMigracao(raiz, n))})`).join(',\n'),
    '  ) AS v(arquivo, md5) LOOP',
    '    SELECT ma.checksum INTO v_atual FROM public.migracoes_aplicadas ma WHERE ma.arquivo = r.arquivo LIMIT 1;',
    '    IF NOT FOUND THEN',
    "      IF left(r.arquivo, 5) IN ('0000_', '0001_') THEN",
    '        INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)',
    "        VALUES ('plataforma', NULL, r.arquivo, r.md5, 'registro retroativo')",
    '        ON CONFLICT (escopo, arquivo) DO NOTHING;',
    '      ELSE',
    "        RAISE EXCEPTION 'A migração % não está registrada em migracoes_aplicadas: aplique as migrações em ordem.', r.arquivo;",
    '      END IF;',
    '    ELSIF v_atual IS NULL OR v_atual = md5(r.arquivo) THEN',
    '      UPDATE public.migracoes_aplicadas SET checksum = r.md5 WHERE arquivo = r.arquivo;',
    '    ELSIF v_atual <> r.md5 THEN',
    "      RAISE EXCEPTION 'A migração % mudou depois de aplicada (assinatura no banco %, no arquivo %). Correção é migração nova, nunca editar a aplicada.',",
    '        r.arquivo, v_atual, r.md5;',
    '    END IF;',
    '  END LOOP;',
    'END',
    '$checksums$;',
    FIM_CHECKSUMS
  ].join('\n');
}

/**
 * Cada migração a partir da 0012 tem o bloco de assinaturas, e ele bate com
 * os arquivos anteriores. Arquivo antigo editado quebra o bloco de todas as
 * migrações seguintes.
 * @param {string} raiz
 * @returns {string[]}
 */
function conferirChecksums(raiz) {
  /** @type {string[]} */
  const erros = [];
  for (const nome of arquivosDeMigracao(raiz)) {
    const numero = nome.slice(0, 4);
    if (numero < PRIMEIRA_COM_CHECKSUMS) continue;
    const texto = fs.readFileSync(path.join(raiz, 'banco', 'migracoes', nome), 'utf8').replace(/\r\n/g, '\n');
    const i = texto.indexOf(INICIO_CHECKSUMS);
    const j = texto.indexOf(FIM_CHECKSUMS);
    if (i < 0 || j < i) {
      erros.push(`Assinaturas: ${nome} não tem o bloco ${INICIO_CHECKSUMS} ` +
        `(rode node scripts/gerar-catalogo-sql.js --checksums ${numero}).`);
      continue;
    }
    if (texto.slice(i, j + FIM_CHECKSUMS.length) !== gerarChecksumsSql(raiz, numero)) {
      erros.push(`Assinaturas: o bloco de ${nome} não bate com as migrações anteriores. ` +
        'Migração já aplicada não pode mudar; se a migração é nova e ainda não foi aplicada, ' +
        `gere o bloco de novo (node scripts/gerar-catalogo-sql.js --checksums ${numero}).`);
    }
  }
  return erros;
}

/**
 * Último bloco gerado nas migrações, em ordem de número.
 * @param {string} raiz
 * @param {string} [inicio]
 * @param {string} [fim]
 * @returns {{ arquivo: string, bloco: string } | null}
 */
function ultimoBlocoDasMigracoes(raiz, inicio = INICIO, fim = FIM) {
  const pasta = path.join(raiz, 'banco', 'migracoes');
  const arquivos = fs.readdirSync(pasta).filter((n) => /^\d{4}_.*\.sql$/.test(n)).sort();
  /** @type {{ arquivo: string, bloco: string } | null} */
  let achado = null;
  for (const nome of arquivos) {
    const texto = fs.readFileSync(path.join(pasta, nome), 'utf8');
    const i = texto.lastIndexOf(inicio);
    const j = texto.lastIndexOf(fim);
    if (i >= 0 && j > i) achado = { arquivo: nome, bloco: texto.slice(i, j + fim.length) };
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
  /** @type {string[]} */
  const erros = [];
  if (achado.bloco.replace(/\r\n/g, '\n') !== esperado) {
    erros.push(`Catálogo SQL: o bloco gerado de ${achado.arquivo} não bate com os manifestos. ` +
      'Rode node scripts/gerar-catalogo-sql.js e cole o resultado numa migração nova.');
  }
  erros.push(...conferirDonos(raiz, Plataforma.modulos.lista()));
  erros.push(...conferirChecksums(raiz));
  return erros;
}

/**
 * Dono de cada tabela no banco: o último bloco <<donos-tabelas>> e, depois
 * dele, cada app.isolar_tabela('public.<tabela>', '<dono>') das migrações
 * seguintes (a última chamada vale). Tem que bater com manifesto.tabelas.
 * Tabela nova ou dono trocado: migração NOVA com app.isolar_tabela, nunca
 * editar a migração do bloco.
 * @param {string} raiz
 * @param {any[]} manifestos
 * @returns {string[]}
 */
function conferirDonos(raiz, manifestos) {
  /** @type {Map<string, string>} */
  const esperado = new Map();
  for (const m of manifestos.filter((x) => x && x.id)) {
    for (const t of m.tabelas || []) esperado.set(String(t), m.id);
  }
  const pasta = path.join(raiz, 'banco', 'migracoes');
  const arquivos = fs.readdirSync(pasta).filter((n) => /^\d{4}_.*\.sql$/.test(n)).sort();
  /** @type {Map<string, string>} */
  const noBanco = new Map();
  let temBloco = false;
  const reBloco = /\(\s*'([a-z0-9_]+)'\s*,\s*'([a-z0-9_]+)'\s*\)/g;
  const reIsolar = /app\.isolar_tabela\(\s*'(?:public\.)?([a-z0-9_]+)'\s*,\s*'([a-z0-9_]+)'\s*\)/g;
  for (const nome of arquivos) {
    // Linha de comentário não conta (exemplo de uso na documentação).
    const texto = fs.readFileSync(path.join(pasta, nome), 'utf8').replace(/^\s*--(?! <<).*$/gm, '');
    const i = texto.lastIndexOf(INICIO_DONOS);
    const j = texto.lastIndexOf(FIM_DONOS);
    if (i >= 0 && j > i) {
      temBloco = true;
      noBanco.clear();
      for (const [, t, d] of texto.slice(i, j).matchAll(reBloco)) noBanco.set(t, d);
    }
    for (const [, t, d] of texto.matchAll(reIsolar)) noBanco.set(t, d);
  }
  if (!temBloco) return [];
  /** @type {string[]} */
  const erros = [];
  for (const [t, d] of esperado) {
    if (noBanco.get(t) !== d) {
      erros.push(`Isolamento: a tabela ${t} é do módulo ${d} no manifesto, mas no banco o dono é ` +
        `${noBanco.get(t) || 'ninguém'}. Crie uma migração NOVA com ` +
        `SELECT app.isolar_tabela('public.${t}', '${d}'); (não edite migração já aplicada).`);
    }
  }
  return erros;
}

if (require.main === module) {
  const raiz = path.resolve(__dirname, '..');
  if (process.argv.includes('--conferir')) {
    const erros = conferirCatalogo(raiz);
    for (const e of erros) console.error(e);
    if (erros.length) process.exit(1);
    console.log('Catálogo ok.');
  } else if (process.argv.includes('--checksums')) {
    const numero = process.argv[process.argv.indexOf('--checksums') + 1] || '';
    if (!/^\d{4}$/.test(numero)) {
      console.error('Use: node scripts/gerar-catalogo-sql.js --checksums NNNN (número da migração nova)');
      process.exit(1);
    }
    process.stdout.write(gerarChecksumsSql(raiz, numero) + '\n');
  } else if (process.argv.includes('--donos')) {
    const { Plataforma } = carregarPlataforma(raiz);
    process.stdout.write(gerarDonosSql(Plataforma.modulos.lista()) + '\n');
  } else {
    const { Plataforma } = carregarPlataforma(raiz);
    process.stdout.write(gerarCatalogoSql(Plataforma.modulos.lista()) + '\n');
  }
}

module.exports = {
  gerarCatalogoSql, gerarDonosSql, gerarChecksumsSql, ultimoBlocoDasMigracoes, conferirCatalogo, conferirDonos,
  conferirChecksums, versaoDoCatalogo, md5DaMigracao,
  INICIO, FIM, INICIO_DONOS, FIM_DONOS, INICIO_CHECKSUMS, FIM_CHECKSUMS, PRIMEIRA_COM_CHECKSUMS
};
