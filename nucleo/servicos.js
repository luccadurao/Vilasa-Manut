// @ts-check
// ============================================================================
// NÚCLEO — SERVIÇOS COMUNS: anexos, notificações (sininho) e calendário
// Parte do núcleo (ver nucleo/nucleo.js, que monta a API pública).
//
// Qualquer módulo usa por Plataforma.anexos / .notificacoes / .calendario ou
// pelo ctx: ctx.servico('nucleo.anexos' | 'nucleo.notificacoes' |
// 'nucleo.calendario'). O banco (0010) confere tudo de novo na RLS e no
// Storage: empresa da sessão, módulo ligado e permissão.
// Numeração e auditoria não têm parte no front: são do banco (app.numerar,
// app.auditar), para não haver número repetido nem histórico pulado.
// Envio de anexo e de aviso exige rede; leitura de aviso e de feriado usa o
// cache offline.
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

  const BUCKET = 'anexos';
  const LIMITE_ANEXO = 10 * 1024 * 1024;
  const TIPOS_ANEXO = Object.freeze(['image/png', 'image/jpeg', 'image/webp', 'image/gif', 'application/pdf']);
  const NOME_TECNICO = /^[a-z][a-z0-9_]{0,62}$/;
  const ID_REGISTRO = /^[A-Za-z0-9_-]{1,64}$/;
  const INTERVALO_SININHO = 5 * 60 * 1000;

  function plataforma() { return root.Plataforma; }

  /** @param {string} permissao */
  function pode(permissao) {
    const P = plataforma();
    return !!(P && P.permissoes && P.permissoes.pode(permissao));
  }

  function online() {
    return !(root.navigator && root.navigator.onLine === false);
  }

  /** @param {string} oQue */
  function exigirRede(oQue) {
    if (!online()) throw new Error(`${oQue} precisa de internet. Nada foi enviado; tente de novo com sinal.`);
  }

  function cliente() { return N.clienteBanco(); }

  /** Empresa da sessão (o caminho do anexo começa por ela). */
  function empresaId() {
    const u = root.usuarioLogado;
    const id = u && (u.empresa_id || (u.empresa && u.empresa.id));
    if (!id) throw new Error('Sessão sem empresa: entre de novo.');
    return String(id);
  }

  /**
   * O módulo precisa estar ligado para a empresa (o banco confere de novo).
   * @param {string} modulo
   */
  function moduloLigado(modulo) {
    if (modulo === 'nucleo') return true;
    const P = plataforma();
    const carregados = P && P.modulos && typeof P.modulos.carregados === 'function' ? P.modulos.carregados() : [];
    return carregados.includes(modulo);
  }

  // --------------------------------------------------------------------------
  // Anexos
  // --------------------------------------------------------------------------

  /**
   * A mesma regra do banco (app.pode_anexo): nucleo.anexos.<acao> e ver o
   * módulo dono (<modulo>.ver; nucleo.cadastros.ver para anexo do núcleo).
   * @param {string} modulo
   * @param {'ver' | 'enviar'} acao
   */
  function podeAnexo(modulo, acao) {
    const verModulo = modulo === 'nucleo' ? 'nucleo.cadastros.ver' : `${modulo}.ver`;
    return pode(`nucleo.anexos.${acao}`) && pode(verModulo);
  }

  /**
   * Confere o arquivo antes de gastar rede: tamanho e tipo.
   * @param {{ size?: number, type?: string, name?: string } | null | undefined} arquivo
   * @returns {string | null} o problema, ou null se está ok
   */
  function problemaDoArquivo(arquivo) {
    if (!arquivo || typeof arquivo.size !== 'number') return 'Escolha um arquivo.';
    if (arquivo.size <= 0) return 'O arquivo está vazio.';
    if (arquivo.size > LIMITE_ANEXO) return 'O arquivo passa de 10 MB.';
    if (!TIPOS_ANEXO.includes(String(arquivo.type || ''))) return 'Só imagem (PNG, JPG, WEBP, GIF) ou PDF.';
    return null;
  }

  /**
   * Nome seguro para o caminho no Storage (sem acento, espaço nem barra).
   * @param {string} nome
   */
  function nomeSeguro(nome) {
    const limpo = String(nome || 'arquivo')
      .normalize('NFD').replace(/[̀-ͯ]/g, '')
      .replace(/[^A-Za-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '');
    return (limpo || 'arquivo').slice(-80);
  }

  /**
   * Envia um arquivo e registra o anexo do registro.
   * @param {{ modulo: string, tabela: string, registroId: string | number, arquivo: any }} p
   */
  async function enviarAnexo(p) {
    const { modulo, tabela, arquivo } = p || /** @type {any} */ ({});
    const registroId = String(p && p.registroId != null ? p.registroId : '');
    if (!NOME_TECNICO.test(String(modulo || '')) || !NOME_TECNICO.test(String(tabela || ''))) {
      throw new Error('Anexo sem módulo ou tabela válidos.');
    }
    if (!podeAnexo(modulo, 'enviar')) throw new Error('Seu perfil não pode enviar anexos aqui.');
    if (!ID_REGISTRO.test(registroId)) throw new Error('Anexo sem registro válido.');
    if (!moduloLigado(modulo)) throw new Error('Esse módulo não está ligado para a empresa.');
    const problema = problemaDoArquivo(arquivo);
    if (problema) throw new Error(problema);
    exigirRede('Enviar anexo');
    const caminho = `${empresaId()}/${modulo}/${tabela}/${registroId}/${Date.now()}-${nomeSeguro(arquivo.name)}`;
    const envio = await cliente().storage.from(BUCKET).upload(caminho, arquivo, { contentType: arquivo.type, upsert: false });
    if (envio && envio.error) throw new Error(`Não consegui enviar: ${envio.error.message || envio.error}`);
    const r = await cliente().from('anexos').insert([{
      modulo_id: modulo,
      tabela,
      registro_id: registroId,
      caminho,
      nome: String(arquivo.name || 'arquivo').slice(0, 200),
      tipo_mime: arquivo.type,
      tamanho: arquivo.size
    }]).select().maybeSingle();
    if (r && r.error) throw new Error(`O arquivo subiu, mas o anexo não foi registrado: ${r.error.message || r.error}`);
    if (!r || !r.data) throw new Error('O arquivo subiu, mas o anexo não foi registrado (sem permissão).');
    return r.data;
  }

  /**
   * Anexos ativos de um registro, do mais novo ao mais antigo.
   * @param {string} modulo
   * @param {string} tabela
   * @param {string | number} registroId
   */
  async function listarAnexos(modulo, tabela, registroId) {
    if (!podeAnexo(modulo, 'ver')) return [];
    const r = await cliente().from('anexos').select('*')
      .eq('modulo_id', modulo).eq('tabela', tabela).eq('registro_id', String(registroId))
      .eq('ativo', true).order('criado_em', { ascending: false });
    if (r && r.error) throw new Error(r.error.message || String(r.error));
    return r && Array.isArray(r.data) ? r.data : [];
  }

  /**
   * Endereço temporário (assinado) para abrir o arquivo.
   * @param {string} caminho
   * @param {number} [segundos]
   */
  async function urlAnexo(caminho, segundos) {
    exigirRede('Abrir anexo');
    const validade = typeof segundos === 'number' && segundos > 0 ? Math.min(3600, Math.floor(segundos)) : 300;
    const r = await cliente().storage.from(BUCKET).createSignedUrl(caminho, validade);
    if (r && r.error) throw new Error(r.error.message || String(r.error));
    return r && r.data ? r.data.signedUrl : null;
  }

  /**
   * Inativa (nada é apagado; o arquivo fica para o histórico).
   * @param {string} id
   */
  async function inativarAnexo(id) {
    if (!pode('nucleo.anexos.enviar')) throw new Error('Seu perfil não pode inativar anexos.');
    exigirRede('Inativar anexo');
    const r = await cliente().from('anexos').update({ ativo: false }).eq('id', id).select().maybeSingle();
    if (r && r.error) throw new Error(r.error.message || String(r.error));
    if (!r || !r.data) throw new Error('Nada foi inativado: sem permissão ou anexo não encontrado.');
    return r.data;
  }

  // --------------------------------------------------------------------------
  // Notificações
  // --------------------------------------------------------------------------

  /**
   * @param {string} chave
   * @param {() => any} consulta
   * @returns {Promise<any[]>}
   */
  async function lerComCache(chave, consulta) {
    if (typeof root.lerDadosComFallbackOffline === 'function') {
      const r = await root.lerDadosComFallbackOffline(chave, consulta, { modulo: 'nucleo' });
      return r && Array.isArray(r.data) ? r.data : [];
    }
    const r = await consulta();
    if (r && r.error) throw new Error(r.error.message || String(r.error));
    return r && Array.isArray(r.data) ? r.data : [];
  }

  /**
   * Os avisos do usuário (dele e dos cargos dele), mais novos primeiro,
   * com "lida" marcada. O banco só devolve o que é dele.
   */
  async function listarNotificacoes() {
    const avisos = await lerComCache('notificacoes', () => cliente().from('notificacoes')
      .select('id, modulo_id, titulo, texto, link, criado_em, para_perfil, para_cargo')
      .order('criado_em', { ascending: false }).limit(50));
    const ids = avisos.map((a) => a && a.id).filter(Boolean);
    // Só as marcações dos avisos listados: a tabela só cresce e o Supabase
    // corta em 1000 linhas.
    const lidas = ids.length
      ? await lerComCache('notificacoes_lidas', () => cliente().from('notificacoes_lidas')
        .select('notificacao_id').in('notificacao_id', ids))
      : [];
    const jaLidas = new Set(lidas.map((l) => String(l && l.notificacao_id)));
    return avisos.map((a) => Object.assign({}, a, { lida: jaLidas.has(String(a.id)) }));
  }

  /** @param {any[]} lista */
  function contarNaoLidas(lista) {
    return (Array.isArray(lista) ? lista : []).filter((a) => a && !a.lida).length;
  }

  /** @param {string} id */
  async function marcarLida(id) {
    exigirRede('Marcar aviso como lido');
    const r = await cliente().from('notificacoes_lidas').insert([{ notificacao_id: id }]);
    // Já marcado antes (outro aparelho): tudo bem.
    if (r && r.error && !/duplicate key|23505/i.test(String(r.error.code || '') + String(r.error.message || ''))) {
      throw new Error(r.error.message || String(r.error));
    }
    return true;
  }

  /**
   * Publica um aviso para um perfil ou para um cargo (um dos dois).
   * @param {{ modulo: string, titulo: string, texto?: string, paraPerfil?: string, paraCargo?: string, link?: any }} p
   */
  async function enviarNotificacao(p) {
    if (!pode('nucleo.notificacoes.enviar')) throw new Error('Seu perfil não pode enviar avisos.');
    const q = p || /** @type {any} */ ({});
    const { modulo, titulo } = q;
    if (!String(titulo || '').trim()) throw new Error('Aviso sem título.');
    if (!q.paraPerfil === !q.paraCargo) throw new Error('Escolha uma pessoa ou um cargo para o aviso.');
    exigirRede('Enviar aviso');
    const r = await cliente().rpc('notificar', {
      p_modulo: modulo,
      p_titulo: titulo,
      p_texto: q.texto || null,
      p_para_perfil: q.paraPerfil || null,
      p_para_cargo: q.paraCargo || null,
      p_link: q.link || null
    });
    if (r && r.error) throw new Error(r.error.message || String(r.error));
    return r ? r.data : null;
  }

  // Sininho: um botão com o número de não lidas e um painel com a lista.
  const sininho = {
    /** @type {any} */ el: null,
    /** @type {any[]} */ lista: [],
    aberto: false,
    /** @type {any} */ timer: null,
    ligadoOnline: false,
    geracao: 0
  };

  function desenharSininho() {
    const el = sininho.el;
    if (!el) return;
    const P = plataforma();
    const quando = (/** @type {any} */ v) => (P && P.formatar ? P.formatar.dataHora(v) : String(v || ''));
    const n = contarNaoLidas(sininho.lista);
    const painel = !sininho.aberto ? '' : `<div data-sino="painel" class="absolute z-50 mt-2 right-0 w-72 max-w-[85vw] max-h-96 overflow-y-auto bg-white border border-slate-200 rounded-xl shadow-lg text-left">
      ${sininho.lista.length ? sininho.lista.map((a) => `<div class="p-2.5 border-b border-slate-100 ${a.lida ? 'opacity-60' : ''}">
        <div class="text-xs font-black text-slate-900">${esc(a.titulo)}</div>
        ${a.texto ? `<div class="text-[11px] text-slate-600 whitespace-pre-line">${esc(a.texto)}</div>` : ''}
        <div class="flex justify-between items-center mt-1 text-[10px] text-slate-400">
          <span>${esc(quando(a.criado_em))}</span>
          ${a.lida ? '' : `<button data-sino="lida" data-id="${esc(a.id)}" class="font-bold text-blue-700">Marcar como lido</button>`}
        </div>
      </div>`).join('') : '<div class="p-3 text-xs text-slate-500">Nenhum aviso.</div>'}
    </div>`;
    el.innerHTML = `<div class="relative inline-block">
      <button data-sino="abrir" type="button" class="relative text-slate-600 hover:text-slate-900 px-1" title="Avisos" aria-label="Avisos${n ? `: ${n} não lido(s)` : ''}">
        <i class="fa-solid fa-bell"></i>
        ${n ? `<span class="absolute -top-1.5 -right-1.5 min-w-[1rem] h-4 px-1 rounded-full bg-rose-600 text-white text-[9px] font-black leading-4 text-center">${n > 99 ? '99+' : n}</span>` : ''}
      </button>
      ${painel}
    </div>`;
  }

  async function atualizarSininho() {
    if (!sininho.el || !root.usuarioLogado) return;
    const minha = ++sininho.geracao;
    try {
      const lista = await listarNotificacoes();
      if (minha !== sininho.geracao) return;
      sininho.lista = lista;
    } catch (e) {
      // Sem aviso novo não é erro de tela: fica o que já estava.
    }
    desenharSininho();
  }

  /**
   * Liga o sininho no elemento dado (cabeçalho). Atualiza agora, ao voltar a
   * rede e a cada 5 minutos.
   * @param {any} el
   */
  function iniciarSininho(el) {
    if (!el) return;
    pararSininho();
    sininho.el = el;
    sininho.aberto = false;
    if (!el.__sininhoLigado && typeof el.addEventListener === 'function') {
      el.__sininhoLigado = true;
      el.addEventListener('click', async (/** @type {any} */ ev) => {
        const alvo = ev.target && ev.target.closest ? ev.target.closest('[data-sino]') : null;
        if (!alvo) return;
        const acao = alvo.getAttribute('data-sino');
        if (acao === 'abrir') { sininho.aberto = !sininho.aberto; desenharSininho(); }
        if (acao === 'lida') {
          const id = alvo.getAttribute('data-id');
          try {
            await marcarLida(id);
            sininho.lista = sininho.lista.map((a) => (String(a.id) === String(id) ? Object.assign({}, a, { lida: true }) : a));
          } catch (e) {
            if (typeof root.alert === 'function') root.alert(/** @type {Error} */ (e).message || String(e));
          }
          desenharSininho();
        }
      });
    }
    if (!sininho.ligadoOnline && typeof root.addEventListener === 'function') {
      sininho.ligadoOnline = true;
      root.addEventListener('online', () => { atualizarSininho(); });
    }
    // Sem relógio (ambiente de teste), atualiza só ao abrir e ao voltar a rede.
    if (typeof root.setInterval === 'function') {
      sininho.timer = root.setInterval(() => { atualizarSininho(); }, INTERVALO_SININHO);
    }
    desenharSininho();
    return atualizarSininho();
  }

  function pararSininho() {
    if (sininho.timer && typeof root.clearInterval === 'function') root.clearInterval(sininho.timer);
    sininho.timer = null;
    sininho.lista = [];
    sininho.geracao += 1;
    if (sininho.el) sininho.el.innerHTML = '';
    sininho.el = null;
  }

  // --------------------------------------------------------------------------
  // Calendário
  // --------------------------------------------------------------------------

  /**
   * Data de calendário 'AAAA-MM-DD' (Date vira a data no fuso da empresa).
   * @param {unknown} valor
   * @returns {string | null}
   */
  function dataDeCalendario(valor) {
    if (typeof valor === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(valor)) {
      // '2026-02-31' passa na regex, mas não existe (o banco recusaria).
      const d = new Date(`${valor}T12:00:00Z`);
      return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === valor ? valor : null;
    }
    const d = valor instanceof Date ? valor : (valor == null || valor === '' ? null : new Date(/** @type {any} */ (valor)));
    if (!d || Number.isNaN(d.getTime())) return null;
    const fuso = N.regional ? N.regional().fuso : 'America/Sao_Paulo';
    // en-CA formata como AAAA-MM-DD.
    return new Intl.DateTimeFormat('en-CA', { timeZone: fuso, year: 'numeric', month: '2-digit', day: '2-digit' }).format(d);
  }

  /** Feriados ativos da empresa (cache offline). */
  async function feriados() {
    const linhas = await lerComCache('cad_feriados', () => cliente().from('feriados').select('*').order('data'));
    return linhas.filter((f) => f && f.ativo !== false);
  }

  /**
   * Regra do dia útil (a mesma de public.dia_util): segunda a sexta, fora
   * dos feriados da empresa e do local.
   * @param {unknown} data
   * @param {any[]} listaFeriados
   * @param {string | null} [localId]
   */
  function ehDiaUtil(data, listaFeriados, localId) {
    const dia = dataDeCalendario(data);
    if (!dia) return false;
    const semana = new Date(`${dia}T12:00:00Z`).getUTCDay();
    if (semana === 0 || semana === 6) return false;
    return !(Array.isArray(listaFeriados) ? listaFeriados : []).some((f) => f && f.ativo !== false
      && String(f.data).slice(0, 10) === dia
      && (!f.local_id || (localId != null && String(f.local_id) === String(localId))));
  }

  /**
   * @param {unknown} data
   * @param {string | null} [localId]
   */
  async function diaUtil(data, localId) {
    return ehDiaUtil(data, await feriados(), localId);
  }

  Object.assign(N, {
    anexosApi: Object.freeze({
      enviar: enviarAnexo,
      listar: listarAnexos,
      url: urlAnexo,
      inativar: inativarAnexo,
      problemaDoArquivo,
      LIMITE: LIMITE_ANEXO,
      TIPOS: TIPOS_ANEXO
    }),
    notificacoesApi: Object.freeze({
      listar: listarNotificacoes,
      contarNaoLidas,
      marcarLida,
      enviar: enviarNotificacao,
      iniciarSininho,
      pararSininho,
      atualizarSininho
    }),
    calendarioApi: Object.freeze({
      feriados,
      diaUtil,
      ehDiaUtil
    }),
    iniciarSininho
  });
})(/** @type {any} */ (typeof globalThis !== 'undefined' ? globalThis : window));
