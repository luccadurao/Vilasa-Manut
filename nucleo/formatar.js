// @ts-check
// ============================================================================
// NÚCLEO — FORMATAR E UTIL: data, hora, moeda, número e documento pela
// empresa da sessão; escape de HTML e leitura paginada.
// Parte do núcleo (ver nucleo/nucleo.js, que monta a API pública).
//
// Módulo novo usa Plataforma.formatar (ou ctx.formatar), nunca
// toLocaleString('pt-BR') fixo: cada cliente tem o próprio locale, moeda e fuso
// (empresas.locale, moeda e fuso; padrão pt-BR, BRL, America/Sao_Paulo).
// ============================================================================

/**
 * @param {any} root
 */
(function (root) {
  'use strict';

  /** @type {any} */
  const N = root.__PlataformaInterno;
  if (!N) throw new Error('Carregue nucleo/base.js antes das outras partes do núcleo.');

  const PADRAO = Object.freeze({ locale: 'pt-BR', moeda: 'BRL', fuso: 'America/Sao_Paulo' });

  /** @type {Map<string, { locale: string, moeda: string, fuso: string }>} */
  const regionaisValidados = new Map();
  /** @type {Map<string, any>} */
  const formatadores = new Map();

  /**
   * Locale, moeda e fuso da empresa (da pessoa dada ou da logada).
   * Valor inválido cai no padrão, para a tela nunca quebrar por cadastro ruim.
   * @param {any} [usuario]
   * @returns {{ locale: string, moeda: string, fuso: string }}
   */
  function regional(usuario) {
    const pessoa = usuario === undefined ? root.usuarioLogado : usuario;
    const empresa = pessoa && pessoa.empresa && typeof pessoa.empresa === 'object' ? pessoa.empresa : {};
    const texto = (/** @type {unknown} */ v, /** @type {string} */ p) => (typeof v === 'string' && v.trim() ? v.trim() : p);
    const pedido = [texto(empresa.locale, PADRAO.locale), texto(empresa.moeda, PADRAO.moeda).toUpperCase(), texto(empresa.fuso, PADRAO.fuso)];
    const chave = pedido.join('|');
    const guardado = regionaisValidados.get(chave);
    if (guardado) return Object.assign({}, guardado);
    let [locale, moeda, fuso] = pedido;
    try { new Intl.NumberFormat(locale); } catch (e) { locale = PADRAO.locale; }
    try { new Intl.NumberFormat(locale, { style: 'currency', currency: moeda }); } catch (e) { moeda = PADRAO.moeda; }
    try { new Intl.DateTimeFormat(locale, { timeZone: fuso }); } catch (e) { fuso = PADRAO.fuso; }
    const valido = Object.freeze({ locale, moeda, fuso });
    regionaisValidados.set(chave, valido);
    return Object.assign({}, valido);
  }

  /**
   * Formatador Intl guardado por locale + opções (criar um por valor pesa no celular).
   * @param {'data' | 'numero'} tipo
   * @param {string} locale
   * @param {Record<string, any>} opcoes
   */
  function formatador(tipo, locale, opcoes) {
    const chave = `${tipo}|${locale}|${JSON.stringify(opcoes)}`;
    let f = formatadores.get(chave);
    if (!f) {
      f = tipo === 'data' ? new Intl.DateTimeFormat(locale, opcoes) : new Intl.NumberFormat(locale, opcoes);
      formatadores.set(chave, f);
    }
    return f;
  }

  /**
   * @param {unknown} valor
   * @returns {Date | null}
   */
  function comoData(valor) {
    if (valor == null || valor === '') return null;
    // 'AAAA-MM-DD' sozinho é data de calendário: meio-dia UTC para não virar o dia anterior no fuso.
    if (typeof valor === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(valor)) {
      const d = new Date(valor + 'T12:00:00Z');
      return Number.isNaN(d.getTime()) ? null : d;
    }
    const d = valor instanceof Date ? valor : new Date(/** @type {any} */ (valor));
    return Number.isNaN(d.getTime()) ? null : d;
  }

  /**
   * @param {unknown} valor
   * @returns {number | null}
   */
  function comoNumero(valor) {
    if (valor == null || valor === '') return null;
    const n = typeof valor === 'number' ? valor : Number(valor);
    return Number.isFinite(n) ? n : null;
  }

  const VAZIO = '—';

  /**
   * @param {unknown} valor
   * @param {any} [usuario]
   */
  function data(valor, usuario) {
    const d = comoData(valor);
    if (!d) return VAZIO;
    const r = regional(usuario);
    const soData = typeof valor === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(valor);
    return formatador('data', r.locale, { timeZone: soData ? 'UTC' : r.fuso, day: '2-digit', month: '2-digit', year: 'numeric' }).format(d);
  }

  /**
   * @param {unknown} valor
   * @param {any} [usuario]
   */
  function hora(valor, usuario) {
    const d = comoData(valor);
    if (!d) return VAZIO;
    const r = regional(usuario);
    return formatador('data', r.locale, { timeZone: r.fuso, hour: '2-digit', minute: '2-digit' }).format(d);
  }

  /**
   * @param {unknown} valor
   * @param {any} [usuario]
   */
  function dataHora(valor, usuario) {
    const d = comoData(valor);
    if (!d) return VAZIO;
    const r = regional(usuario);
    return formatador('data', r.locale, {
      timeZone: r.fuso, day: '2-digit', month: '2-digit', year: 'numeric', hour: '2-digit', minute: '2-digit'
    }).format(d);
  }

  /**
   * @param {unknown} valor
   * @param {any} [usuario]
   */
  function moeda(valor, usuario) {
    const n = comoNumero(valor);
    if (n === null) return VAZIO;
    const r = regional(usuario);
    return formatador('numero', r.locale, { style: 'currency', currency: r.moeda }).format(n);
  }

  /**
   * @param {unknown} valor
   * @param {number} [casas] casas decimais máximas (padrão 2)
   * @param {any} [usuario]
   */
  function numero(valor, casas, usuario) {
    const n = comoNumero(valor);
    if (n === null) return VAZIO;
    const r = regional(usuario);
    const max = typeof casas === 'number' && casas >= 0 ? Math.min(20, Math.floor(casas)) : 2;
    return formatador('numero', r.locale, { maximumFractionDigits: max }).format(n);
  }

  /**
   * CPF (11 dígitos) ou CNPJ (14) com máscara; outro tamanho volta como veio.
   * @param {unknown} valor
   */
  function documento(valor) {
    const bruto = String(valor == null ? '' : valor).trim();
    if (!bruto) return VAZIO;
    const d = bruto.replace(/\D/g, '');
    if (d.length === 11) return d.replace(/^(\d{3})(\d{3})(\d{3})(\d{2})$/, '$1.$2.$3-$4');
    if (d.length === 14) return d.replace(/^(\d{2})(\d{3})(\d{3})(\d{4})(\d{2})$/, '$1.$2.$3/$4-$5');
    return bruto;
  }

  /**
   * Texto seguro para colocar em HTML.
   * @param {unknown} v
   */
  function esc(v) {
    return String(v == null ? '' : v)
      .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
  }

  /**
   * Lê todas as linhas de uma consulta em páginas (o Supabase devolve no
   * máximo 1000 por vez). montar(de, ate) devolve a consulta com .range.
   * Erro em qualquer página interrompe e é lançado: nada de lista pela metade.
   * @param {(de: number, ate: number) => any} montar
   * @param {number} [tamanho]
   * @returns {Promise<any[]>}
   */
  async function paginar(montar, tamanho) {
    const passo = typeof tamanho === 'number' && tamanho > 0 ? Math.floor(tamanho) : 1000;
    /** @type {any[]} */
    const todas = [];
    for (let de = 0; ; de += passo) {
      const { data: linhas, error } = await montar(de, de + passo - 1);
      if (error) throw new Error(error.message || String(error));
      if (!Array.isArray(linhas) || linhas.length === 0) break;
      todas.push(...linhas);
      if (linhas.length < passo) break;
    }
    return todas;
  }

  Object.assign(N, {
    esc,
    regional,
    paginar,
    formatarApi: Object.freeze({ data, hora, dataHora, moeda, numero, documento, regional }),
    utilApi: Object.freeze({ esc, paginar })
  });
})(/** @type {any} */ (typeof globalThis !== 'undefined' ? globalThis : window));
