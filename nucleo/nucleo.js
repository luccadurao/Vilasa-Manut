// @ts-check
// ============================================================================
// NÚCLEO DA PLATAFORMA — montagem
// Junta as partes (nucleo/base.js, resolver.js, permissoes.js, sessao.js,
// telas.js, marca.js, carregador.js, termos.js, formatar.js, cadastros.js,
// servicos.js e modulos.js), registra o manifesto do
// núcleo e publica window.Plataforma. Carregue por último entre elas.
// Nenhuma parte cita módulo de produto pelo nome: o núcleo só percorre o
// que cada manifesto registrou.
// ============================================================================

/**
 * @param {any} root
 */
(function (root) {
  'use strict';

  /** @type {any} */
  const N = root.__PlataformaInterno;
  if (!N) throw new Error('Carregue nucleo/base.js antes das outras partes do núcleo.');

  // Antes um arquivo só carregava inteiro ou não carregava; com partes, uma
  // pode faltar (ex.: precache incompleto). Melhor parar aqui, dizendo qual,
  // do que publicar um Plataforma com buraco que quebra longe da causa.
  const SINAL_DE_CADA_PARTE = {
    base: 'registrar', resolver: 'resolver', permissoes: 'pode', sessao: 'lerSessao',
    telas: 'abrirTela', marca: 'urlCanonica', carregador: 'carregar', termos: 'lerTermo',
    formatar: 'esc', cadastros: 'abrirCadastros', servicos: 'iniciarSininho', modulos: 'abrirModulos'
  };
  for (const [parte, funcao] of Object.entries(SINAL_DE_CADA_PARTE)) {
    if (typeof N[funcao] !== 'function') {
      throw new Error(`Núcleo incompleto: a parte nucleo/${parte}.js não carregou.`);
    }
  }

  const VERSAO_NUCLEO = N.VERSAO_NUCLEO;
  const implementacoes = N.implementacoes;
  const CHAVE_EMPRESA = N.CHAVE_EMPRESA;
  const CHAVE_SESSAO = N.CHAVE_SESSAO;
  const CHAVE_SESSAO_ANTERIOR = N.CHAVE_SESSAO_ANTERIOR;
  const termo = N.termo;

  /** @param {...any} a */ function abrirTela(...a) { return N.abrirTela(...a); }
  /** @param {...any} a */ function acoesQr(...a) { return N.acoesQr(...a); }
  /** @param {...any} a */ function aplicarMarca(...a) { return N.aplicarMarca(...a); }
  /** @param {...any} a */ function carregar(...a) { return N.carregar(...a); }
  /** @param {...any} a */ function codigoEmpresa(...a) { return N.codigoEmpresa(...a); }
  /** @param {...any} a */ function codigoEmpresaPadrao(...a) { return N.codigoEmpresaPadrao(...a); }
  /** @param {...any} a */ function contratoDe(...a) { return N.contratoDe(...a); }
  /** @param {...any} a */ function definirModulo(...a) { return N.definirModulo(...a); }
  /** @param {...any} a */ function descarregar(...a) { return N.descarregar(...a); }
  /** @param {...any} a */ function efetivas(...a) { return N.efetivas(...a); }
  /** @param {...any} a */ function embrulharSessao(...a) { return N.embrulharSessao(...a); }
  /** @param {...any} a */ function emitir(...a) { return N.emitir(...a); }
  /** @param {...any} a */ function garantirCarregados(...a) { return N.garantirCarregados(...a); }
  /** @param {...any} a */ function garantirSecoes(...a) { return N.garantirSecoes(...a); }
  /** @param {...any} a */ function gravarSessao(...a) { return N.gravarSessao(...a); }
  /** @param {...any} a */ function lembrarEmpresa(...a) { return N.lembrarEmpresa(...a); }
  /** @param {...any} a */ function lerEmpresaLembrada(...a) { return N.lerEmpresaLembrada(...a); }
  /** @param {...any} a */ function lerSessao(...a) { return N.lerSessao(...a); }
  /** @param {...any} a */ function lerUrlQr(...a) { return N.lerUrlQr(...a); }
  /** @param {...any} a */ function lista(...a) { return N.lista(...a); }
  /** @param {...any} a */ function matrizTraduzida(...a) { return N.matrizTraduzida(...a); }
  /** @param {...any} a */ function montarBarra(...a) { return N.montarBarra(...a); }
  /** @param {...any} a */ function montarMenu(...a) { return N.montarMenu(...a); }
  /** @param {...any} a */ function nomeDaMarca(...a) { return N.nomeDaMarca(...a); }
  /** @param {...any} a */ function ouvir(...a) { return N.ouvir(...a); }
  /** @param {...any} a */ function pode(...a) { return N.pode(...a); }
  /** @param {...any} a */ function podeAcaoLegada(...a) { return N.podeAcaoLegada(...a); }
  /** @param {...any} a */ function podeVerTela(...a) { return N.podeVerTela(...a); }
  /** @param {...any} a */ function prefixoArquivo(...a) { return N.prefixoArquivo(...a); }
  /** @param {...any} a */ function primeiraVisivel(...a) { return N.primeiraVisivel(...a); }
  /** @param {...any} a */ function registrar(...a) { return N.registrar(...a); }
  /** @param {...any} a */ function relatoriosDaTela(...a) { return N.relatoriosDaTela(...a); }
  /** @param {...any} a */ function resolver(...a) { return N.resolver(...a); }
  /** @param {...any} a */ function resolverEGuardar(...a) { return N.resolverEGuardar(...a); }
  /** @param {...any} a */ function resolverFuncao(...a) { return N.resolverFuncao(...a); }
  /** @param {...any} a */ function siteAtual(...a) { return N.siteAtual(...a); }
  /** @param {...any} a */ function telasDe(...a) { return N.telasDe(...a); }
  /** @param {...any} a */ function traduzirAba(...a) { return N.traduzirAba(...a); }
  /** @param {...any} a */ function traduzirAcao(...a) { return N.traduzirAcao(...a); }
  /** @param {...any} a */ function urlBaseQr(...a) { return N.urlBaseQr(...a); }
  /** @param {...any} a */ function urlCanonica(...a) { return N.urlCanonica(...a); }
  /** @param {...any} a */ function usuarioDeSessao(...a) { return N.usuarioDeSessao(...a); }

  // Serviços do núcleo, para ctx.servico('nucleo.locais' | 'nucleo.ativos').
  implementacoes.set('nucleo', Object.freeze({
    iniciar: null, parar: null, relatorios: {}, qr: {}, funcoes: {},
    // Telas do núcleo vêm das partes (nucleo/cadastros.js, nucleo/modulos.js).
    telas: Object.freeze({ abrirCadastros: N.abrirCadastros, abrirModulos: N.abrirModulos }),
    servicos: Object.freeze({
      'nucleo.locais': () => (Array.isArray(root.cacheLocais) ? root.cacheLocais.slice() : []),
      'nucleo.ativos': () => (Array.isArray(root.cacheAtivos) ? root.cacheAtivos.slice() : []),
      // Cadastros comuns: Promise com as linhas ativas da empresa.
      'nucleo.pessoas': () => N.listarCadastro('pessoas'),
      'nucleo.parceiros': () => N.listarCadastro('parceiros'),
      // Serviços comuns (nucleo/servicos.js): objetos com as funções.
      'nucleo.anexos': () => N.anexosApi,
      'nucleo.notificacoes': () => N.notificacoesApi,
      'nucleo.calendario': () => N.calendarioApi
    })
  }));

  registrar({
    id: 'nucleo',
    nome: 'Núcleo',
    versao: VERSAO_NUCLEO,
    categoria: 'plataforma',
    estagio: 'estavel',
    obrigatorio: true,
    embutido: true,
    depende: {},
    scripts: [],
    permissoes: {
      'relatorios.exportar': 'Exportar e imprimir os relatórios da tela atual',
      'nucleo.todos_locais': 'Ver e lançar em todos os locais da empresa',
      'nucleo.cadastros.ver': 'Ver os cadastros comuns (pessoas, parceiros, centros de custo, unidades)',
      'nucleo.cadastros.editar': 'Criar, editar e inativar os cadastros comuns',
      'nucleo.auditoria.ver': 'Ver o histórico de alterações (quem mudou o quê)',
      'nucleo.anexos.ver': 'Ver e baixar anexos (fotos e documentos)',
      'nucleo.anexos.enviar': 'Enviar e inativar anexos',
      'nucleo.notificacoes.enviar': 'Enviar avisos para pessoas e cargos'
    },
    // Contrato v2: o que é da plataforma (empresa, acesso, locais e ativos).
    tabelas: [
      'empresas', 'modulos', 'empresa_modulos', 'empresa_modulos_historico',
      'permissoes', 'cargos', 'cargo_permissoes', 'plataforma_usuarios',
      'migracoes_aplicadas', 'configuracoes_plataforma', 'configuracoes_sistema',
      'perfis_usuarios', 'locais', 'locais_niveis', 'obras', 'obras_base',
      'tipos_ativo', 'equipamentos', 'equipamentos_historico', 'ativos',
      'pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras',
      'numeracoes', 'auditoria', 'anexos', 'notificacoes', 'notificacoes_lidas',
      'feriados', 'turnos'
    ],
    rpcs: ['resolver_login', 'meu_perfil', 'qr_equipamento', 'rls_auto_enable', 'notificar', 'dia_util',
      'plataforma_modulos', 'plataforma_definir_modulo'],
    fornece: {
      'nucleo.locais': 'Locais da empresa e o local ativo',
      'nucleo.ativos': 'Ativos (equipamentos) da empresa',
      'nucleo.pessoas': 'Pessoas da empresa (cadastro comum)',
      'nucleo.parceiros': 'Clientes, fornecedores e prestadores (cadastro comum)',
      'nucleo.anexos': 'Enviar, listar e abrir anexos de qualquer registro',
      'nucleo.notificacoes': 'Avisos para pessoas e cargos',
      'nucleo.calendario': 'Feriados, turnos e dia útil'
    },
    eventos: { emite: ['nucleo.contexto_mudou'] },
    offline: {
      tabelas: ['equipamentos', 'obras'],
      cache: ['obras_ativas', 'obras', 'equipamentos',
        'cad_pessoas', 'cad_parceiros', 'cad_centros_custo', 'cad_unidades_medida', 'cad_campos_extras',
        'cad_feriados', 'cad_turnos', 'notificacoes', 'notificacoes_lidas']
    },
    cargos_padrao: {
      mecanico: ['nucleo.anexos.ver', 'nucleo.anexos.enviar'],
      encarregado: ['nucleo.anexos.ver'],
      almoxarife: ['relatorios.exportar', 'nucleo.anexos.ver', 'nucleo.anexos.enviar'],
      pcm: ['relatorios.exportar', 'nucleo.cadastros.ver', 'nucleo.anexos.ver', 'nucleo.anexos.enviar',
        'nucleo.notificacoes.enviar'],
      gestor: ['relatorios.exportar', 'nucleo.todos_locais', 'nucleo.cadastros.ver', 'nucleo.anexos.ver',
        'nucleo.notificacoes.enviar'],
      engenheiro: ['relatorios.exportar', 'nucleo.todos_locais', 'nucleo.cadastros.ver', 'nucleo.anexos.ver',
        'nucleo.anexos.enviar', 'nucleo.notificacoes.enviar'],
      admin: ['relatorios.exportar', 'nucleo.todos_locais', 'nucleo.cadastros.ver', 'nucleo.cadastros.editar',
        'nucleo.auditoria.ver', 'nucleo.anexos.ver', 'nucleo.anexos.enviar', 'nucleo.notificacoes.enviar']
    },
    acoes_legadas: {
      exportar_relatorios: 'relatorios.exportar'
    },
    // A tela de cadastros é do núcleo (nucleo/cadastros.js); o rótulo vem dos termos.
    telas: [{
      id: 'cadastros',
      rotulo: 'Cadastros',
      icone: 'fa-address-book',
      ordem: 95,
      permissao: 'nucleo.cadastros.ver',
      abrir: 'abrirCadastros',
      titulo_relatorio: 'Cadastros'
    }, {
      // Só o operador da plataforma (plataforma_usuarios), não um cargo da
      // empresa: por isso operador: true e permissão vazia (nucleo/modulos.js).
      id: 'modulos',
      rotulo: 'Módulos',
      icone: 'fa-puzzle-piece',
      ordem: 96,
      permissao: '',
      operador: true,
      abrir: 'abrirModulos',
      titulo_relatorio: 'Módulos'
    }],
    extensoes: {}
  });

  /** @type {import('./tipos.js').ApiNucleo} */
  const api = {
    modulos: {
      registrar,
      lista,
      resolver,
      resolverEGuardar,
      carregar,
      garantirCarregados,
      descarregar,
      definir: definirModulo,
      implementacao: (/** @type {string} */ id) => implementacoes.get(id) || null,
      carregados: () => (N.estado.resultadoCarga ? N.estado.resultadoCarga.carregados.slice() : []),
      ultimaResolucao: () => N.estado.resolucaoGuardada,
      ultimaCarga: () => N.estado.resultadoCarga
    },
    permissoes: {
      pode,
      traduzirAcao,
      traduzirAba,
      podeAcaoLegada,
      podeVerTela,
      efetivas,
      matrizTraduzida
    },
    sessao: {
      CHAVE: CHAVE_SESSAO,
      CHAVE_ANTERIOR: CHAVE_SESSAO_ANTERIOR,
      CHAVE_EMPRESA,
      get CODIGO_EMPRESA_PADRAO() { return codigoEmpresaPadrao(); },
      codigoEmpresa,
      lerEmpresaLembrada,
      lembrarEmpresa,
      embrulhar: embrulharSessao,
      gravar: gravarSessao,
      ler: lerSessao,
      usuarioDe: usuarioDeSessao,
      contratoDe
    },
    eventos: { emitir, ouvir },
    extensoes: { relatoriosDaTela, montarBarra, qr: acoesQr },
    telas: { ordenadas: () => telasDe(), montarMenu, garantirSecoes, primeiraVisivel, abrir: abrirTela },
    resolverFuncao,
    definirModulo,
    qr: { get URL_BASE() { return urlBaseQr(); }, urlCanonica, lerUrl: lerUrlQr },
    marca: { nome: nomeDaMarca, prefixoArquivo, site: siteAtual, aplicar: aplicarMarca },
    termo,
    formatar: N.formatarApi,
    cadastros: Object.freeze({
      listar: N.listarCadastro,
      camposExtras: N.camposExtras,
      montarRegistro: N.montarRegistro,
      gravar: N.gravarCadastro,
      camposMudados: N.camposMudados
    }),
    util: N.utilApi,
    anexos: N.anexosApi,
    notificacoes: N.notificacoesApi,
    calendario: N.calendarioApi
  };

  root.Plataforma = api;
  // Apelido antigo. Some quando nenhum script chamar mais por Vilasa.
  root.Vilasa = api;
  // As partes já se ligaram entre si: o objeto interno sai do window.
  delete root.__PlataformaInterno;
})(/** @type {any} */ (typeof globalThis !== 'undefined' ? globalThis : window));
