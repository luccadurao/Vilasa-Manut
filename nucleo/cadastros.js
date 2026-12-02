// @ts-check
// ============================================================================
// NÚCLEO — CADASTROS COMUNS: pessoas, parceiros, centros de custo, unidades,
// feriados e turnos
// Parte do núcleo (ver nucleo/nucleo.js, que monta a API pública).
//
// A tela "Cadastros" (sec-cadastros) é do núcleo: qualquer módulo (Vendas,
// RH, Financeiro, manutenção) usa esses cadastros por FK, sem recriar.
// Ler exige nucleo.cadastros.ver; gravar, nucleo.cadastros.editar (o banco
// confere o mesmo na RLS da 0008). Nada é apagado: inativar e reativar.
// Leitura pelo cache offline; gravação só com rede (não é lançamento de campo).
// Feriados e turnos (0010) qualquer usuário da empresa lê (o dia útil usa);
// gravar segue nucleo.cadastros.editar. O botão "Histórico" lê a auditoria
// (0010) e só aparece com nucleo.auditoria.ver.
// ============================================================================

/**
 * @param {any} root
 */
(function (root) {
  'use strict';

  /** @type {any} */
  const N = root.__PlataformaInterno;
  if (!N) throw new Error('Carregue nucleo/base.js antes das outras partes do núcleo.');

  /** @param {...any} a */ function esc(...a) { return N.esc(...a); }

  /**
   * @typedef {Object} CampoCadastro
   * @property {string} chave
   * @property {string} rotulo
   * @property {boolean} [obrigatorio]
   * @property {'texto' | 'email' | 'documento' | 'tipos' | 'pai' | 'grandeza' | 'data' | 'hora' | 'dias' | 'local'} [tipo]
   */

  /**
   * @typedef {Object} EntidadeCadastro
   * @property {string} tabela
   * @property {string} cache chave em offline.cache do manifesto do núcleo
   * @property {string} termo chave do termo (plural) para o título
   * @property {string} ordem coluna de ordenação
   * @property {CampoCadastro[]} campos
   * @property {string[]} colunas colunas mostradas na lista
   * @property {boolean} [semExtras] a tabela não tem a coluna extras
   */

  const TIPOS_PARCEIRO = ['cliente', 'fornecedor', 'prestador'];
  const GRANDEZAS = ['quantidade', 'massa', 'volume', 'tempo', 'distancia', 'area', 'energia'];
  const DIAS_SEMANA = ['Dom', 'Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb'];

  /** @type {Record<string, EntidadeCadastro>} */
  const ENTIDADES = {
    pessoas: {
      tabela: 'pessoas', cache: 'cad_pessoas', termo: 'pessoa.plural', ordem: 'nome',
      campos: [
        { chave: 'nome', rotulo: 'Nome', obrigatorio: true },
        { chave: 'documento', rotulo: 'Documento', tipo: 'documento' },
        { chave: 'matricula', rotulo: 'Matrícula' },
        { chave: 'email', rotulo: 'E-mail', tipo: 'email' },
        { chave: 'telefone', rotulo: 'Telefone' }
      ],
      colunas: ['nome', 'documento', 'matricula']
    },
    parceiros: {
      tabela: 'parceiros', cache: 'cad_parceiros', termo: 'parceiro.plural', ordem: 'nome',
      campos: [
        { chave: 'nome', rotulo: 'Nome', obrigatorio: true },
        { chave: 'documento', rotulo: 'Documento', tipo: 'documento' },
        { chave: 'tipos', rotulo: 'Tipo', tipo: 'tipos', obrigatorio: true },
        { chave: 'contato', rotulo: 'Contato' },
        { chave: 'email', rotulo: 'E-mail', tipo: 'email' },
        { chave: 'telefone', rotulo: 'Telefone' }
      ],
      colunas: ['nome', 'documento', 'tipos']
    },
    centros_custo: {
      tabela: 'centros_custo', cache: 'cad_centros_custo', termo: 'centro_custo.plural', ordem: 'codigo',
      campos: [
        { chave: 'codigo', rotulo: 'Código', obrigatorio: true },
        { chave: 'nome', rotulo: 'Nome', obrigatorio: true },
        { chave: 'pai_id', rotulo: 'Dentro de', tipo: 'pai' }
      ],
      colunas: ['codigo', 'nome']
    },
    unidades_medida: {
      tabela: 'unidades_medida', cache: 'cad_unidades_medida', termo: 'unidade.plural', ordem: 'sigla',
      campos: [
        { chave: 'sigla', rotulo: 'Sigla', obrigatorio: true },
        { chave: 'nome', rotulo: 'Nome', obrigatorio: true },
        { chave: 'grandeza', rotulo: 'Grandeza', tipo: 'grandeza' }
      ],
      colunas: ['sigla', 'nome', 'grandeza']
    },
    feriados: {
      tabela: 'feriados', cache: 'cad_feriados', termo: 'feriado.plural', ordem: 'data', semExtras: true,
      campos: [
        { chave: 'data', rotulo: 'Data', tipo: 'data', obrigatorio: true },
        { chave: 'nome', rotulo: 'Nome', obrigatorio: true },
        { chave: 'local_id', rotulo: 'Só em', tipo: 'local' }
      ],
      colunas: ['data', 'nome', 'local_id']
    },
    turnos: {
      tabela: 'turnos', cache: 'cad_turnos', termo: 'turno.plural', ordem: 'nome',
      campos: [
        { chave: 'nome', rotulo: 'Nome', obrigatorio: true },
        { chave: 'inicio', rotulo: 'Início', tipo: 'hora', obrigatorio: true },
        { chave: 'fim', rotulo: 'Fim', tipo: 'hora', obrigatorio: true },
        { chave: 'dias', rotulo: 'Dias', tipo: 'dias', obrigatorio: true }
      ],
      colunas: ['nome', 'inicio', 'fim', 'dias']
    }
  };

  const estado = {
    aba: 'pessoas',
    busca: '',
    inativos: false,
    /** @type {any[]} */
    linhas: [],
    /** @type {any[]} */
    extras: [],
    /** @type {any | null} */
    editando: null,
    /** @type {{ id: string, linhas: any[] } | null} */
    historico: null,
    mensagem: ''
  };

  function plataforma() { return root.Plataforma; }

  /** @param {string} permissao */
  function pode(permissao) {
    const P = plataforma();
    return !!(P && P.permissoes && P.permissoes.pode(permissao));
  }

  /** @param {string} chave */
  function termo(chave) {
    const P = plataforma();
    return P && typeof P.termo === 'function' ? P.termo(chave) : chave;
  }

  function cliente() {
    if (typeof root.obterClienteSupabase === 'function') {
      const c = root.obterClienteSupabase();
      if (c) return c;
    }
    if (root.db) return root.db;
    throw new Error('sem conexão com o banco');
  }

  /** "Todos os locais" / "Todas as filiais", pelo termo e gênero da empresa. */
  function textoTodosLocais() {
    const feminino = typeof N.generoDoLocal === 'function' && N.generoDoLocal(N.termosDaPessoa()) === 'f';
    return `${feminino ? 'Todas as' : 'Todos os'} ${termo('local.nivel1.plural').toLowerCase()}`;
  }

  /** Locais da empresa (cache do núcleo), para o feriado de um local só. */
  /** @returns {any[]} */
  function locais() {
    return Array.isArray(root.cacheLocais) ? root.cacheLocais : [];
  }

  /**
   * Lê pelo cache offline (núcleo é o dono das chaves cad_*).
   * @param {string} chave
   * @param {() => any} consulta
   * @returns {Promise<any[]>}
   */
  async function lerComCache(chave, consulta) {
    if (typeof root.lerDadosComFallbackOffline === 'function') {
      const r = await root.lerDadosComFallbackOffline(chave, consulta, { modulo: 'nucleo' });
      if (r && r.error) throw new Error(r.error.message || String(r.error));
      return r && Array.isArray(r.data) ? r.data : [];
    }
    const r = await consulta();
    if (r && r.error) throw new Error(r.error.message || String(r.error));
    return r && Array.isArray(r.data) ? r.data : [];
  }

  /**
   * Linhas de um cadastro (ativas por padrão). Também é o serviço do núcleo.
   * @param {string} entidade
   * @param {{ inativos?: boolean }} [opcoes]
   */
  async function listarCadastro(entidade, opcoes) {
    const def = ENTIDADES[entidade];
    if (!def) throw new Error(`Cadastro "${entidade}" não existe.`);
    // Paginado: o Supabase corta em 1000 linhas por consulta.
    const linhas = await lerComCache(def.cache, async () => ({
      data: await N.paginar((/** @type {number} */ de, /** @type {number} */ ate) =>
        cliente().from(def.tabela).select('*').order(def.ordem).range(de, ate)),
      error: null
    }));
    return opcoes && opcoes.inativos ? linhas : linhas.filter((l) => l && l.ativo !== false);
  }

  /**
   * Esquema dos campos extras da empresa para a entidade (ativos, em ordem).
   * @param {string} entidade
   */
  async function camposExtras(entidade) {
    const linhas = await lerComCache('cad_campos_extras',
      () => cliente().from('campos_extras').select('*').order('ordem'));
    return linhas
      .filter((c) => c && c.entidade === entidade && c.ativo !== false)
      .sort((a, b) => (Number(a.ordem) || 0) - (Number(b.ordem) || 0));
  }

  /**
   * Monta o registro a gravar a partir dos valores do formulário; devolve
   * os erros de preenchimento em vez de gravar algo incompleto.
   * @param {string} entidade
   * @param {Record<string, any>} valores
   * @param {any[]} extras esquema de campos_extras
   * @returns {{ registro: Record<string, any>, erros: string[] }}
   */
  function montarRegistro(entidade, valores, extras) {
    const def = ENTIDADES[entidade];
    /** @type {Record<string, any>} */
    const registro = {};
    /** @type {string[]} */
    const erros = [];
    for (const campo of def.campos) {
      let v = valores[campo.chave];
      if (campo.tipo === 'tipos') {
        v = (Array.isArray(v) ? v : []).filter((t) => TIPOS_PARCEIRO.includes(t));
        if (campo.obrigatorio && v.length === 0) erros.push(`Escolha ao menos um ${campo.rotulo.toLowerCase()}.`);
        registro[campo.chave] = v;
        continue;
      }
      if (campo.tipo === 'dias') {
        v = Array.from(new Set((Array.isArray(v) ? v : []).map(Number)))
          .filter((d) => Number.isInteger(d) && d >= 0 && d <= 6).sort((a, b) => a - b);
        if (campo.obrigatorio && v.length === 0) erros.push('Escolha ao menos um dia.');
        registro[campo.chave] = v;
        continue;
      }
      v = typeof v === 'string' ? v.trim() : v;
      if (campo.tipo === 'data' && v && !/^\d{4}-\d{2}-\d{2}$/.test(v)) erros.push(`${campo.rotulo} inválida.`);
      if (campo.tipo === 'hora' && v && !/^([01]\d|2[0-3]):[0-5]\d(:[0-5]\d)?$/.test(v)) erros.push(`${campo.rotulo} inválida.`);
      if (campo.tipo === 'documento' && typeof v === 'string') v = v.replace(/[^\dA-Za-z]/g, '');
      if (campo.tipo === 'email' && v && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v)) erros.push(`${campo.rotulo} inválido.`);
      if (campo.obrigatorio && (v == null || v === '')) erros.push(`Preencha ${campo.rotulo}.`);
      registro[campo.chave] = v === '' ? null : v;
    }
    /** @type {Record<string, any>} */
    const extrasValor = {};
    for (const c of extras) {
      let v = valores[`extras.${c.chave}`];
      v = typeof v === 'string' ? v.trim() : v;
      if (c.obrigatorio && (v == null || v === '')) erros.push(`Preencha ${c.rotulo}.`);
      if (v == null || v === '') continue;
      if (c.tipo === 'numero') {
        const n = Number(String(v).replace(',', '.'));
        if (!Number.isFinite(n)) { erros.push(`${c.rotulo} precisa ser número.`); continue; }
        v = n;
      }
      if (c.tipo === 'lista' && Array.isArray(c.opcoes) && !c.opcoes.map(String).includes(String(v))) {
        erros.push(`${c.rotulo}: escolha uma das opções.`);
        continue;
      }
      extrasValor[c.chave] = v;
    }
    if (!def.semExtras) registro.extras = extrasValor;
    return { registro, erros };
  }

  /**
   * Grava (cria ou altera). Exige rede e nucleo.cadastros.editar.
   * @param {string} entidade
   * @param {Record<string, any>} registro
   * @param {string | null} id
   */
  async function gravarCadastro(entidade, registro, id) {
    const def = ENTIDADES[entidade];
    if (!def) throw new Error(`Cadastro "${entidade}" não existe.`);
    if (!pode('nucleo.cadastros.editar')) throw new Error('Seu perfil não pode editar cadastros.');
    if (root.navigator && root.navigator.onLine === false) {
      throw new Error('Cadastro precisa de internet. Nada foi gravado; tente de novo com sinal.');
    }
    const tabela = cliente().from(def.tabela);
    const r = id
      ? await tabela.update(registro).eq('id', id).select().maybeSingle()
      : await tabela.insert([registro]).select().maybeSingle();
    if (r && r.error) {
      const msg = String(r.error.message || r.error);
      if (/duplicate key|unique/i.test(msg)) throw new Error('Já existe um cadastro com esse código, sigla, nome ou data.');
      throw new Error(msg);
    }
    // RLS barrou em silêncio (0 linhas): não dizer "Salvo".
    if (!r || !r.data) throw new Error('Nada foi gravado: sem permissão ou cadastro não encontrado.');
    return r.data;
  }

  // --------------------------------------------------------------------------
  // Tela
  // --------------------------------------------------------------------------

  function secao() {
    const doc = root.document;
    return doc && typeof doc.getElementById === 'function' ? doc.getElementById('sec-cadastros') : null;
  }

  /**
   * @param {any} linha
   * @param {string} coluna
   */
  function valorNaLista(linha, coluna) {
    const P = plataforma();
    const v = linha[coluna];
    if (coluna === 'documento') return P && P.formatar ? P.formatar.documento(v) : String(v || '');
    if (coluna === 'tipos') return Array.isArray(v) ? v.join(', ') : '';
    if (coluna === 'dias') return Array.isArray(v) ? v.map((d) => DIAS_SEMANA[Number(d)] || '?').join(', ') : '';
    if (coluna === 'data') return P && P.formatar ? P.formatar.data(v) : String(v || '');
    if (coluna === 'inicio' || coluna === 'fim') return v ? String(v).slice(0, 5) : '—';
    if (coluna === 'local_id') {
      if (!v) return textoTodosLocais();
      const l = locais().find((x) => String(x.id) === String(v));
      return l ? String(l.nome || l.codigo || v) : String(v);
    }
    return v == null || v === '' ? '—' : String(v);
  }

  function linhasFiltradas() {
    const termoBusca = estado.busca.trim().toLowerCase();
    return estado.linhas.filter((l) => {
      if (!estado.inativos && l.ativo === false) return false;
      if (!termoBusca) return true;
      return Object.values(l).some((v) => typeof v === 'string' && v.toLowerCase().includes(termoBusca));
    });
  }

  /**
   * @param {CampoCadastro} campo
   * @param {any} atual
   */
  function htmlCampo(campo, atual) {
    const nome = esc(campo.chave);
    const texto = campo.tipo === 'documento' ? termo('documento') : campo.rotulo;
    const rotulo = `${esc(texto)}${campo.obrigatorio ? ' *' : ''}`;
    const base = 'w-full bg-white border border-slate-300 rounded-lg p-2 text-sm';
    if (campo.tipo === 'tipos') {
      const marcados = Array.isArray(atual) ? atual : [];
      return `<fieldset class="text-xs"><legend class="font-bold text-slate-600 mb-1">${rotulo}</legend>${TIPOS_PARCEIRO.map((t) =>
        `<label class="mr-3"><input type="checkbox" data-tipo="${esc(t)}" ${marcados.includes(t) ? 'checked' : ''}> ${esc(t)}</label>`).join('')}</fieldset>`;
    }
    if (campo.tipo === 'pai') {
      // Nem o próprio nem os que estão dentro dele (evita ciclo A→B→A).
      const proibidos = new Set();
      if (estado.editando && estado.editando.id) {
        proibidos.add(estado.editando.id);
        for (let mudou = true; mudou;) {
          mudou = false;
          for (const l of estado.linhas) {
            if (l.pai_id && proibidos.has(l.pai_id) && !proibidos.has(l.id)) { proibidos.add(l.id); mudou = true; }
          }
        }
      }
      const opcoes = estado.linhas.filter((l) => l.ativo !== false && !proibidos.has(l.id));
      return `<label class="block text-xs font-bold text-slate-600">${rotulo}<select name="${nome}" class="${base}"><option value="">—</option>${opcoes.map((o) =>
        `<option value="${esc(o.id)}" ${atual === o.id ? 'selected' : ''}>${esc(o.codigo)} - ${esc(o.nome)}</option>`).join('')}</select></label>`;
    }
    if (campo.tipo === 'grandeza') {
      return `<label class="block text-xs font-bold text-slate-600">${rotulo}<select name="${nome}" class="${base}">${GRANDEZAS.map((g) =>
        `<option value="${esc(g)}" ${(atual || 'quantidade') === g ? 'selected' : ''}>${esc(g)}</option>`).join('')}</select></label>`;
    }
    if (campo.tipo === 'dias') {
      const marcados = (Array.isArray(atual) ? atual : [1, 2, 3, 4, 5]).map(Number);
      return `<fieldset class="text-xs"><legend class="font-bold text-slate-600 mb-1">${rotulo}</legend>${DIAS_SEMANA.map((d, i) =>
        `<label class="mr-2"><input type="checkbox" data-dia="${i}" ${marcados.includes(i) ? 'checked' : ''}> ${esc(d)}</label>`).join('')}</fieldset>`;
    }
    if (campo.tipo === 'local') {
      const rotuloLocal = `${esc(campo.rotulo)} ${esc(termo('local.nivel1'))}`;
      return `<label class="block text-xs font-bold text-slate-600">${rotuloLocal}<select name="${nome}" class="${base}"><option value="">${esc(textoTodosLocais())}</option>${locais().map((l) =>
        `<option value="${esc(l.id)}" ${String(atual) === String(l.id) ? 'selected' : ''}>${esc(l.nome || l.codigo || l.id)}</option>`).join('')}</select></label>`;
    }
    if (campo.tipo === 'data' || campo.tipo === 'hora') {
      const valor = atual == null ? '' : (campo.tipo === 'hora' ? String(atual).slice(0, 5) : String(atual).slice(0, 10));
      return `<label class="block text-xs font-bold text-slate-600">${rotulo}<input name="${nome}" type="${campo.tipo === 'data' ? 'date' : 'time'}" value="${esc(valor)}" class="${base}"></label>`;
    }
    const tipoInput = campo.tipo === 'email' ? 'email' : 'text';
    return `<label class="block text-xs font-bold text-slate-600">${rotulo}<input name="${nome}" type="${tipoInput}" value="${esc(atual == null ? '' : atual)}" class="${base}"></label>`;
  }

  /**
   * @param {any} c campo extra
   * @param {any} atual
   */
  function htmlCampoExtra(c, atual) {
    const nome = esc(`extras.${c.chave}`);
    const rotulo = `${esc(c.rotulo)}${c.obrigatorio ? ' *' : ''}`;
    const base = 'w-full bg-white border border-slate-300 rounded-lg p-2 text-sm';
    if (c.tipo === 'lista') {
      const opcoes = Array.isArray(c.opcoes) ? c.opcoes : [];
      return `<label class="block text-xs font-bold text-slate-600">${rotulo}<select name="${nome}" class="${base}"><option value="">—</option>${opcoes.map((/** @type {any} */ o) =>
        `<option value="${esc(o)}" ${String(atual) === String(o) ? 'selected' : ''}>${esc(o)}</option>`).join('')}</select></label>`;
    }
    const tipo = c.tipo === 'numero' ? 'number' : c.tipo === 'data' ? 'date' : 'text';
    return `<label class="block text-xs font-bold text-slate-600">${rotulo}<input name="${nome}" type="${tipo}" step="any" value="${esc(atual == null ? '' : atual)}" class="${base}"></label>`;
  }

  function htmlFormulario() {
    if (!estado.editando) return '';
    const def = ENTIDADES[estado.aba];
    const atual = estado.editando;
    const extrasAtuais = atual.extras && typeof atual.extras === 'object' ? atual.extras : {};
    return `<form data-cad="form" class="bg-slate-50 border border-slate-200 rounded-xl p-3 grid gap-2 sm:grid-cols-2">
      ${def.campos.map((c) => htmlCampo(c, atual[c.chave])).join('')}
      ${estado.extras.map((c) => htmlCampoExtra(c, extrasAtuais[c.chave])).join('')}
      <div class="sm:col-span-2 flex gap-2 justify-end">
        <button type="button" data-cad="cancelar" class="px-3 py-1.5 rounded-lg bg-slate-200 text-xs font-bold">Cancelar</button>
        <button type="submit" class="px-3 py-1.5 rounded-lg bg-emerald-600 text-white text-xs font-black">Salvar</button>
      </div>
    </form>`;
  }

  function desenhar() {
    const sec = secao();
    if (!sec) return;
    const def = ENTIDADES[estado.aba];
    const editar = pode('nucleo.cadastros.editar');
    const abas = Object.keys(ENTIDADES).map((id) =>
      `<button data-cad="aba" data-aba="${esc(id)}" class="px-3 py-1.5 rounded-xl text-xs font-black ${estado.aba === id ? 'bg-amber-500 text-slate-950' : 'bg-slate-800 text-slate-300'}">${esc(termo(ENTIDADES[id].termo))}</button>`).join('');
    sec.innerHTML = htmlTela(def, editar, abas) + htmlHistorico();
    desenharLinhas();
    ligarEventos(sec);
  }

  /** Só o corpo da tabela (busca e filtro não trocam o campo nem o formulário). */
  function desenharLinhas() {
    const sec = secao();
    const corpoTabela = sec && typeof sec.querySelector === 'function' ? sec.querySelector('[data-cad="linhas"]') : null;
    if (!corpoTabela) return;
    const def = ENTIDADES[estado.aba];
    const editar = pode('nucleo.cadastros.editar');
    const verHistorico = pode('nucleo.auditoria.ver');
    const linhas = linhasFiltradas();
    corpoTabela.innerHTML = linhas.length ? linhas.map((l) => `<tr class="border-t border-slate-200 ${l.ativo === false ? 'opacity-50' : ''}">
        ${def.colunas.map((c) => `<td class="p-2">${esc(valorNaLista(l, c))}</td>`).join('')}
        <td class="p-2 text-right whitespace-nowrap">${verHistorico ? `
          <button data-cad="historico" data-id="${esc(l.id)}" class="text-xs font-bold text-slate-600 mr-2">Histórico</button>` : ''}${editar ? `
          <button data-cad="editar" data-id="${esc(l.id)}" class="text-xs font-bold text-blue-700">Editar</button>
          <button data-cad="ativo" data-id="${esc(l.id)}" class="text-xs font-bold ${l.ativo === false ? 'text-emerald-700' : 'text-rose-700'} ml-2">${l.ativo === false ? 'Reativar' : 'Inativar'}</button>` : ''}</td>
      </tr>`).join('') : `<tr><td class="p-3 text-slate-500 text-sm" colspan="${def.colunas.length + 1}">Nada cadastrado.</td></tr>`;
  }

  /**
   * @param {EntidadeCadastro} def
   * @param {boolean} editar
   * @param {string} abas
   */
  function htmlTela(def, editar, abas) {
    return `<div class="space-y-4">
      <div class="bg-slate-950 text-white p-4 rounded-2xl flex flex-wrap items-center justify-between gap-3">
        <h2 class="text-lg font-black">Cadastros</h2>
        <div class="flex flex-wrap gap-1.5">${abas}</div>
      </div>
      ${estado.mensagem ? `<div data-cad="mensagem" class="p-2 rounded-lg bg-amber-100 text-amber-900 text-sm font-bold">${esc(estado.mensagem)}</div>` : ''}
      <div class="flex flex-wrap gap-2 items-center">
        <input data-cad="busca" value="${esc(estado.busca)}" placeholder="Buscar" class="flex-1 min-w-[10rem] bg-white border border-slate-300 rounded-lg p-2 text-sm">
        <label class="text-xs font-bold"><input type="checkbox" data-cad="inativos" ${estado.inativos ? 'checked' : ''}> mostrar inativos</label>
        ${editar ? '<button data-cad="novo" class="px-3 py-1.5 rounded-lg bg-emerald-600 text-white text-xs font-black">Novo</button>' : ''}
      </div>
      ${htmlFormulario()}
      <div class="overflow-x-auto bg-white rounded-xl border border-slate-200">
        <table class="w-full text-sm"><thead class="bg-slate-100 text-xs uppercase text-slate-600"><tr>
          ${def.colunas.map((c) => `<th class="p-2 text-left">${esc(c === 'documento' ? termo('documento') : (def.campos.find((x) => x.chave === c) || { rotulo: c }).rotulo)}</th>`).join('')}<th></th>
        </tr></thead><tbody data-cad="linhas"></tbody></table>
      </div>
    </div>`;
  }

  /**
   * @param {any} form
   * @returns {Record<string, any>}
   */
  function valoresDoFormulario(form) {
    /** @type {Record<string, any>} */
    const valores = {};
    for (const el of Array.from(form.querySelectorAll('[name]'))) {
      const campo = /** @type {any} */ (el);
      valores[campo.name] = campo.value;
    }
    valores.tipos = Array.from(form.querySelectorAll('[data-tipo]'))
      .filter((/** @type {any} */ el) => el.checked)
      .map((/** @type {any} */ el) => el.getAttribute('data-tipo'));
    valores.dias = Array.from(form.querySelectorAll('[data-dia]'))
      .filter((/** @type {any} */ el) => el.checked)
      .map((/** @type {any} */ el) => Number(el.getAttribute('data-dia')));
    return valores;
  }

  /**
   * @param {any} sec
   */
  function ligarEventos(sec) {
    if (sec.__cadastrosLigado) return;
    sec.__cadastrosLigado = true;
    sec.addEventListener('click', (/** @type {any} */ ev) => {
      const alvo = ev.target && ev.target.closest ? ev.target.closest('[data-cad]') : null;
      if (!alvo) return;
      const acao = alvo.getAttribute('data-cad');
      if (acao === 'aba') { estado.aba = alvo.getAttribute('data-aba'); estado.editando = null; estado.historico = null; estado.mensagem = ''; carregarAba(); }
      if (acao === 'historico') abrirHistorico(alvo.getAttribute('data-id'));
      if (acao === 'fechar-historico') { estado.historico = null; desenhar(); }
      if (acao === 'novo') { estado.editando = { ativo: true }; estado.mensagem = ''; desenhar(); }
      if (acao === 'cancelar') { estado.editando = null; desenhar(); }
      if (acao === 'editar') { estado.editando = estado.linhas.find((l) => String(l.id) === alvo.getAttribute('data-id')) || null; desenhar(); }
      if (acao === 'ativo') alternarAtivo(alvo.getAttribute('data-id'));
    });
    sec.addEventListener('input', (/** @type {any} */ ev) => {
      if (ev.target && ev.target.getAttribute && ev.target.getAttribute('data-cad') === 'busca') {
        estado.busca = ev.target.value;
        desenharLinhas();
      }
    });
    sec.addEventListener('change', (/** @type {any} */ ev) => {
      if (ev.target && ev.target.getAttribute && ev.target.getAttribute('data-cad') === 'inativos') {
        estado.inativos = !!ev.target.checked;
        desenharLinhas();
      }
    });
    sec.addEventListener('submit', (/** @type {any} */ ev) => {
      if (!ev.target || ev.target.getAttribute('data-cad') !== 'form') return;
      ev.preventDefault();
      salvarFormulario(ev.target);
    });
  }

  /**
   * @param {any} form
   */
  async function salvarFormulario(form) {
    const { registro, erros } = montarRegistro(estado.aba, valoresDoFormulario(form), estado.extras);
    if (ENTIDADES[estado.aba].semExtras) return gravarDoFormulario(registro, erros);
    // Extras que a tela não mostra (campo inativado, chave de outro módulo) ficam.
    const anteriores = estado.editando && estado.editando.extras && typeof estado.editando.extras === 'object' ? estado.editando.extras : {};
    const daTela = new Set(estado.extras.map((/** @type {any} */ c) => c.chave));
    /** @type {Record<string, any>} */
    const mantidos = {};
    for (const [k, v] of Object.entries(anteriores)) if (!daTela.has(k)) mantidos[k] = v;
    registro.extras = Object.assign(mantidos, registro.extras);
    return gravarDoFormulario(registro, erros);
  }

  /**
   * @param {Record<string, any>} registro
   * @param {string[]} erros
   */
  async function gravarDoFormulario(registro, erros) {
    if (erros.length) { estado.mensagem = erros.join(' '); desenhar(); return; }
    try {
      const id = estado.editando && estado.editando.id ? String(estado.editando.id) : null;
      await gravarCadastro(estado.aba, registro, id);
      estado.editando = null;
      estado.mensagem = 'Salvo.';
      await carregarAba();
    } catch (e) {
      estado.mensagem = /** @type {Error} */ (e).message || String(e);
      desenhar();
    }
  }

  /**
   * @param {string | null} id
   */
  async function alternarAtivo(id) {
    const linha = estado.linhas.find((l) => String(l.id) === String(id));
    if (!linha) return;
    try {
      await gravarCadastro(estado.aba, { ativo: linha.ativo === false }, String(linha.id));
      estado.mensagem = linha.ativo === false ? 'Reativado.' : 'Inativado. Nada foi apagado.';
      await carregarAba();
    } catch (e) {
      estado.mensagem = /** @type {Error} */ (e).message || String(e);
      desenhar();
    }
  }

  /**
   * Campos que mudaram entre o antes e o depois (sem as datas de controle).
   * @param {any} antes
   * @param {any} depois
   */
  function camposMudados(antes, depois) {
    const a = antes && typeof antes === 'object' ? antes : {};
    const d = depois && typeof depois === 'object' ? depois : {};
    return Array.from(new Set(Object.keys(a).concat(Object.keys(d))))
      .filter((k) => k !== 'atualizado_em' && k !== 'criado_em' && JSON.stringify(a[k]) !== JSON.stringify(d[k]));
  }

  /**
   * Lê a auditoria de um registro da aba atual (precisa de rede).
   * @param {string | null} id
   */
  async function abrirHistorico(id) {
    if (!id || !pode('nucleo.auditoria.ver')) return;
    try {
      if (root.navigator && root.navigator.onLine === false) throw new Error('O histórico precisa de internet.');
      const r = await cliente().from('auditoria').select('acao, antes, depois, auth_user_id, em')
        .eq('tabela', ENTIDADES[estado.aba].tabela).eq('registro_id', String(id))
        .order('em', { ascending: false }).limit(100);
      if (r && r.error) throw new Error(r.error.message || String(r.error));
      estado.historico = { id: String(id), linhas: r && Array.isArray(r.data) ? r.data : [] };
      estado.mensagem = '';
    } catch (e) {
      estado.historico = null;
      estado.mensagem = /** @type {Error} */ (e).message || String(e);
    }
    desenhar();
  }

  function htmlHistorico() {
    if (!estado.historico) return '';
    const P = plataforma();
    const quando = (/** @type {any} */ v) => (P && P.formatar ? P.formatar.dataHora(v) : String(v || ''));
    const nomeAcao = { INSERT: 'Criado', UPDATE: 'Alterado', DELETE: 'Apagado' };
    const linhas = estado.historico.linhas;
    return `<div data-cad="historico-painel" class="mt-4 bg-white border border-slate-200 rounded-xl p-3">
      <div class="flex justify-between items-center mb-2">
        <h3 class="text-sm font-black">Histórico</h3>
        <button data-cad="fechar-historico" class="text-xs font-bold text-slate-600">Fechar</button>
      </div>
      ${linhas.length ? `<ul class="text-xs space-y-1.5">${linhas.map((h) => {
        const mudou = h.acao === 'UPDATE' ? camposMudados(h.antes, h.depois) : [];
        return `<li class="border-t border-slate-100 pt-1.5"><span class="font-bold">${esc(/** @type {any} */ (nomeAcao)[h.acao] || h.acao)}</span>
          <span class="text-slate-500">${esc(quando(h.em))}</span>
          ${mudou.length ? `<div class="text-slate-600">${mudou.map((k) => `${esc(k)}: ${esc(JSON.stringify(h.antes ? h.antes[k] : null))} → ${esc(JSON.stringify(h.depois ? h.depois[k] : null))}`).join('<br>')}</div>` : ''}
        </li>`;
      }).join('')}</ul>` : '<div class="text-xs text-slate-500">Sem alterações registradas.</div>'}
    </div>`;
  }

  let geracao = 0;
  async function carregarAba() {
    const minha = ++geracao;
    const aba = estado.aba;
    try {
      const [linhas, extras] = await Promise.all([
        listarCadastro(aba, { inativos: true }),
        camposExtras(aba)
      ]);
      // Outra aba foi pedida no meio: esta resposta não vale mais.
      if (minha !== geracao || aba !== estado.aba) return;
      estado.linhas = linhas;
      estado.extras = extras;
    } catch (e) {
      if (minha !== geracao || aba !== estado.aba) return;
      estado.linhas = [];
      estado.extras = [];
      estado.mensagem = `Não consegui ler: ${/** @type {Error} */ (e).message || e}`;
    }
    desenhar();
  }

  /** Abre a tela Cadastros (manifesto do núcleo, telas[].abrir). */
  async function abrirCadastros() {
    if (!pode('nucleo.cadastros.ver')) throw new Error('Seu perfil não pode ver os cadastros.');
    await carregarAba();
  }

  Object.assign(N, {
    abrirCadastros,
    listarCadastro,
    camposExtras,
    montarRegistro,
    gravarCadastro,
    camposMudados,
    clienteBanco: cliente,
    ENTIDADES_CADASTRO: ENTIDADES
  });
})(/** @type {any} */ (typeof globalThis !== 'undefined' ? globalThis : window));
