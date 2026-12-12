// @ts-check
// ============================================================================
// NÚCLEO — TELA "MÓDULOS" (só para o operador da plataforma)
// Parte do núcleo (ver nucleo/nucleo.js, que monta a API pública).
//
// O operador da plataforma é quem vende e administra o produto (está em
// plataforma_usuarios), nunca uma pessoa do cliente. Ele liga e desliga os
// módulos da empresa da sessão, vê a versão de cada módulo no banco contra a
// do app, o motivo de bloqueio que o resolvedor deu e o histórico.
// Banco: plataforma_modulos() e plataforma_definir_modulo() (0012), que
// chamam app.exigir_operador(); o gatilho da 0003 confere dependências e
// módulos obrigatórios. Tudo aqui exige rede: não é lançamento de campo.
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

  const estado = {
    /** @type {any[]} */
    modulos: [],
    /** @type {any[]} */
    historico: [],
    mensagem: '',
    ocupado: false
  };

  function plataforma() { return root.Plataforma; }

  /** @param {string} chave */
  function termo(chave) {
    const P = plataforma();
    return P && typeof P.termo === 'function' ? P.termo(chave) : chave;
  }

  /** O usuário da sessão é operador da plataforma (meu_perfil da 0012). */
  function ehOperador() {
    const u = root.usuarioLogado;
    return !!(u && u.operador_plataforma === true);
  }

  function cliente() {
    if (typeof root.obterClienteSupabase === 'function') {
      const c = root.obterClienteSupabase();
      if (c) return c;
    }
    if (root.db) return root.db;
    throw new Error('sem conexão com o banco');
  }

  function exigirRede() {
    if (root.navigator && root.navigator.onLine === false) {
      throw new Error('Ligar e desligar módulos precisa de internet.');
    }
  }

  /**
   * Erro do banco em texto para a tela (sem o código VMxxx na frente).
   * @param {any} erro
   */
  function textoDoErro(erro) {
    const msg = String((erro && (erro.message || erro.details)) || erro || 'erro desconhecido');
    return msg.replace(/^VM\d+:\s*/, '');
  }

  /**
   * Chama uma RPC e devolve o data, ou lança o erro em texto.
   * @param {string} nome
   * @param {Record<string, any>} [args]
   */
  async function rpc(nome, args) {
    exigirRede();
    const r = await cliente().rpc(nome, args || {});
    if (r && r.error) throw new Error(textoDoErro(r.error));
    return r ? r.data : null;
  }

  /** Versão de cada módulo no app (manifestos registrados). */
  function versoesDoApp() {
    /** @type {Record<string, string>} */
    const v = {};
    for (const m of N.lista()) v[m.id] = String(m.versao || '');
    return v;
  }

  /** Motivo de bloqueio de cada módulo: resolvedor e falha de carga. */
  function bloqueios() {
    /** @type {Record<string, string>} */
    const b = {};
    const e = N.estado || {};
    for (const r of [e.resolucaoGuardada, e.resultadoCarga]) {
      for (const item of (r && Array.isArray(r.bloqueados) ? r.bloqueados : [])) {
        if (item && item.id && !b[item.id]) b[item.id] = String(item.motivo || '');
      }
    }
    return b;
  }

  /**
   * Situação de um módulo na tela: desligado, bloqueado (com motivo) ou ok.
   * @param {any} m linha de plataforma_modulos
   * @param {Record<string, string>} versoesApp
   * @param {Record<string, string>} motivos
   * @returns {{ texto: string, tipo: 'ok' | 'desligado' | 'bloqueado' | 'fora' }}
   */
  function situacaoDe(m, versoesApp, motivos) {
    if (!versoesApp[m.id]) return { texto: 'Este app não tem o módulo.', tipo: 'fora' };
    if (m.ativo !== true) return { texto: 'Desligado.', tipo: 'desligado' };
    const motivoVersao = N.motivoVersaoBanco(m.id, m.nome, versoesApp[m.id], m.versao_banco || undefined);
    if (motivoVersao) return { texto: motivoVersao, tipo: 'bloqueado' };
    if (motivos[m.id]) return { texto: motivos[m.id], tipo: 'bloqueado' };
    return { texto: 'Ligado.', tipo: 'ok' };
  }

  function secao() {
    const doc = root.document;
    return doc && typeof doc.getElementById === 'function' ? doc.getElementById('sec-modulos') : null;
  }

  /** @param {any} data */
  function formatarData(data) {
    const P = plataforma();
    if (!data) return '';
    return P && P.formatar && typeof P.formatar.dataHora === 'function' ? P.formatar.dataHora(data) : String(data);
  }

  const CORES = {
    ok: 'bg-emerald-100 text-emerald-900',
    desligado: 'bg-slate-100 text-slate-600',
    bloqueado: 'bg-rose-100 text-rose-900',
    fora: 'bg-amber-100 text-amber-900'
  };

  function htmlLinhas() {
    const versoesApp = versoesDoApp();
    const motivos = bloqueios();
    if (!estado.modulos.length) {
      return '<tr><td class="p-3 text-slate-500 text-sm" colspan="5">Nada para mostrar.</td></tr>';
    }
    return estado.modulos.map((m) => {
      const sit = situacaoDe(m, versoesApp, motivos);
      const ligado = m.ativo === true;
      const travado = estado.ocupado || (m.obrigatorio === true && ligado);
      const deps = Array.isArray(m.depende) && m.depende.length ? `Depende de: ${m.depende.join(', ')}` : '';
      return `<tr class="border-t border-slate-200 align-top">
        <td class="p-2"><div class="font-bold">${esc(m.nome || m.id)}</div>
          <div class="text-xs text-slate-500">${esc(m.id)}${m.obrigatorio ? ' · obrigatório' : ''}</div>
          ${deps ? `<div class="text-xs text-slate-500">${esc(deps)}</div>` : ''}</td>
        <td class="p-2 text-xs whitespace-nowrap">banco ${esc(m.versao_banco || '—')}<br>app ${esc(versoesApp[m.id] || '—')}</td>
        <td class="p-2"><span class="inline-block px-2 py-0.5 rounded text-xs font-bold ${CORES[sit.tipo]}">${esc(sit.texto)}</span></td>
        <td class="p-2 text-xs text-slate-500 whitespace-nowrap">${esc(formatarData(m.atualizado_em))}</td>
        <td class="p-2 text-right">
          <button data-mod="alternar" data-id="${esc(m.id)}" ${travado ? 'disabled' : ''}
            class="px-3 py-1.5 rounded-lg text-xs font-black ${travado ? 'bg-slate-200 text-slate-400' : (ligado ? 'bg-rose-600 text-white' : 'bg-emerald-600 text-white')}">${ligado ? 'Desligar' : 'Ligar'}</button>
        </td>
      </tr>`;
    }).join('');
  }

  function htmlHistorico() {
    if (!estado.historico.length) return '<p class="text-sm text-slate-500">Sem mudanças registradas.</p>';
    return `<ul class="space-y-1 text-sm">${estado.historico.map((h) => {
      const acao = h.ativo_depois === true && h.ativo_antes !== true ? 'ligou'
        : (h.ativo_depois === false && h.ativo_antes === true ? 'desligou'
          : (h.config_mudou ? 'mudou a config de' : 'alterou'));
      return `<li><span class="text-slate-500">${esc(formatarData(h.em))}</span> — ${esc(h.por || '')} ${esc(acao)} <b>${esc(h.modulo || '')}</b></li>`;
    }).join('')}</ul>`;
  }

  function desenhar() {
    const sec = secao();
    if (!sec) return;
    sec.innerHTML = `<div class="space-y-4">
      <div class="bg-slate-950 text-white p-4 rounded-2xl flex flex-wrap items-center justify-between gap-3">
        <h2 class="text-lg font-black">${esc(termo('modulo.plural'))}</h2>
        <button data-mod="recarregar" class="px-3 py-1.5 rounded-lg bg-slate-800 text-slate-200 text-xs font-black">Atualizar</button>
      </div>
      <p class="text-xs text-slate-500">Só o operador da plataforma vê esta tela. Vale para a empresa desta sessão.</p>
      ${estado.mensagem ? `<div data-mod="mensagem" class="p-2 rounded-lg bg-amber-100 text-amber-900 text-sm font-bold">${esc(estado.mensagem)}</div>` : ''}
      <div class="overflow-x-auto bg-white rounded-xl border border-slate-200">
        <table class="w-full text-sm"><thead class="bg-slate-100 text-xs uppercase text-slate-600"><tr>
          <th class="p-2 text-left">${esc(termo('modulo'))}</th><th class="p-2 text-left">Versão</th>
          <th class="p-2 text-left">Situação</th><th class="p-2 text-left">Mudou em</th><th></th>
        </tr></thead><tbody data-mod="linhas">${htmlLinhas()}</tbody></table>
      </div>
      <div class="bg-white rounded-xl border border-slate-200 p-3">
        <h3 class="text-sm font-black mb-2">Histórico</h3>
        ${htmlHistorico()}
      </div>
    </div>`;
    ligarEventos(sec);
  }

  /** @param {any} sec */
  function ligarEventos(sec) {
    if (sec.__modulosLigado) return;
    sec.__modulosLigado = true;
    sec.addEventListener('click', (/** @type {any} */ ev) => {
      const alvo = ev.target && ev.target.closest ? ev.target.closest('[data-mod]') : null;
      if (!alvo || alvo.disabled) return;
      const acao = alvo.getAttribute('data-mod');
      if (acao === 'recarregar') { estado.mensagem = ''; carregarLista(); }
      if (acao === 'alternar') alternarModulo(alvo.getAttribute('data-id'));
    });
  }

  /** Lê o catálogo e o histórico (plataforma_modulos). */
  async function carregarLista() {
    try {
      const dados = await rpc('plataforma_modulos');
      estado.modulos = dados && Array.isArray(dados.modulos) ? dados.modulos : [];
      estado.historico = dados && Array.isArray(dados.historico) ? dados.historico : [];
    } catch (e) {
      estado.modulos = [];
      estado.historico = [];
      estado.mensagem = `Não consegui ler: ${/** @type {Error} */ (e).message || e}`;
    }
    desenhar();
  }

  /**
   * Confirma com a pessoa (sem window.confirm, aceita: ambiente de teste).
   * @param {string} texto
   */
  function confirmar(texto) {
    return typeof root.confirm === 'function' ? root.confirm(texto) === true : true;
  }

  /**
   * Relê o meu_perfil, grava na sessão e recarrega a página: o carregador
   * monta de novo só os módulos ligados.
   */
  async function aplicarNaSessao() {
    const perfil = await rpc('meu_perfil');
    if (perfil && typeof root.guardarPerfilNaSessao === 'function') root.guardarPerfilNaSessao(perfil);
    if (root.location && typeof root.location.reload === 'function') {
      root.location.reload();
      return true;
    }
    return false;
  }

  /**
   * Liga ou desliga um módulo (plataforma_definir_modulo).
   * @param {string | null} id
   */
  async function alternarModulo(id) {
    const m = estado.modulos.find((x) => x.id === id);
    if (!m || estado.ocupado) return;
    const ligar = m.ativo !== true;
    const nome = m.nome || m.id;
    const aviso = ligar
      ? `Ligar o módulo ${nome} para esta empresa?`
      : `Desligar o módulo ${nome}? Os dados dele somem da tela e ficam guardados no banco; ao religar, voltam.`;
    if (!confirmar(aviso)) return;
    estado.ocupado = true;
    estado.mensagem = ligar ? 'Ligando…' : 'Desligando…';
    desenhar();
    try {
      await rpc('plataforma_definir_modulo', { p_modulo: m.id, p_ativo: ligar });
      estado.mensagem = `${nome} ${ligar ? 'ligado' : 'desligado'}. Recarregando…`;
      desenhar();
      // Recarga pedida: a página vai sumir, não redesenha.
      if (await aplicarNaSessao()) return;
      estado.ocupado = false;
      desenhar();
    } catch (e) {
      estado.ocupado = false;
      estado.mensagem = /** @type {Error} */ (e).message || String(e);
      desenhar();
    }
  }

  /** Abre a tela Módulos (manifesto do núcleo, telas[].abrir). */
  async function abrirModulos() {
    if (!ehOperador()) throw new Error('Só o operador da plataforma vê os módulos.');
    estado.mensagem = '';
    await carregarLista();
  }

  Object.assign(N, {
    abrirModulos,
    situacaoModulo: situacaoDe,
    estadoTelaModulos: estado
  });
})(/** @type {any} */ (typeof globalThis !== 'undefined' ? globalThis : window));
