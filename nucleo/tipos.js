// @ts-check
// Tipos do contrato entre o núcleo e os módulos. Só o tsc lê este arquivo.
// O site não carrega este script.

/**
 * @typedef {'beta' | 'estavel' | 'descontinuado'} EstagioModulo
 * @typedef {'manutencao' | 'producao' | 'suprimentos' | 'pessoas' | 'plataforma' | 'comercial' | 'financeiro'} CategoriaModulo
 * @typedef {'numero' | 'texto' | 'booleano' | 'lista'} TipoCampoConfig
 * @typedef {'classico' | 'esm'} TipoScriptModulo
 * @typedef {'csv' | 'pdf' | 'png'} FormatoRelatorio
 * @typedef {'csv' | 'impressao' | 'enxuto' | 'png'} EstiloRelatorio
 * @typedef {'completo' | 'enxuto'} ColetaRelatorio
 */

/**
 * @typedef {Object} ScriptModulo
 * @property {string} src
 * @property {TipoScriptModulo} tipo
 */

/**
 * @typedef {Object} TelaModulo
 * @property {string} id
 * @property {string} rotulo
 * @property {string} icone
 * @property {number} ordem
 * @property {string} permissao permissão que abre a tela ('' só em tela de operador)
 * @property {boolean} [operador] tela só do operador da plataforma (só no núcleo; sem permissão de cargo)
 * @property {string} abrir
 * @property {string[]} [abrirArgs]
 * @property {string} titulo_relatorio
 */

/**
 * @typedef {Object} RelatorioModulo
 * @property {string} id
 * @property {string} tela
 * @property {string} rotulo
 * @property {string} [titulo]
 * @property {FormatoRelatorio} formato
 * @property {EstiloRelatorio} estilo
 * @property {ColetaRelatorio} [coleta]
 * @property {string} permissao
 * @property {string} funcao
 */

/**
 * @typedef {Object} AcaoQrModulo
 * @property {string} id
 * @property {string} rotulo
 * @property {boolean} exige_login
 * @property {string} [permissao]
 * @property {string} funcao
 */

/**
 * @typedef {Object} ExtensoesModulo
 * @property {RelatorioModulo[]} [relatorios]
 * @property {AcaoQrModulo[]} [qr]
 * @property {Record<string, string>} [ouve]
 * @property {string[]} [emite]
 */

/**
 * Campo de configuração do módulo por empresa (empresa_modulos.config).
 * @typedef {Object} CampoConfig
 * @property {TipoCampoConfig} tipo
 * @property {number | string | boolean | string[]} padrao
 * @property {number} [min]
 * @property {number} [max]
 * @property {string} [descricao]
 */

/**
 * Eventos do módulo. Nome sempre com o prefixo do módulo que emite ("os.concluida").
 * @typedef {Object} EventosModulo
 * @property {string[]} [emite]
 * @property {Record<string, string>} [ouve] evento → nome da função que trata
 */

/**
 * O que o módulo pode pôr na fila offline e as chaves de cache dele.
 * @typedef {Object} OfflineModulo
 * @property {string[]} [tabelas]
 * @property {string[]} [rpcs]
 * @property {string[]} [cache]
 */

/**
 * Contrato v2. Campos novos: tabelas (obrigatório para o validador), rpcs,
 * fornece, consome, eventos, config, offline e precache. Todo módulo declara
 * depende.nucleo.
 * @typedef {Object} Manifesto
 * @property {string} id
 * @property {string} nome
 * @property {string} versao
 * @property {CategoriaModulo} categoria
 * @property {EstagioModulo} estagio
 * @property {boolean} obrigatorio
 * @property {boolean} [embutido]
 * @property {Record<string, string>} [depende]
 * @property {Record<string, string>} [opcionais]
 * @property {ScriptModulo[]} scripts
 * @property {string[]} [vendor]
 * @property {Record<string, string>} permissoes
 * @property {Record<string, string[]>} [cargos_padrao]
 * @property {Record<string, string>} [acoes_legadas]
 * @property {Record<string, string>} [abas_legadas]
 * @property {TelaModulo[]} [telas]
 * @property {ExtensoesModulo} [extensoes]
 * @property {string[]} [tabelas] tabelas e views de que o módulo é dono
 * @property {string[]} [rpcs] funções public.* de que o módulo é dono
 * @property {Record<string, string>} [fornece] serviço ('<id>.<nome>') → descrição
 * @property {string[]} [consome] serviços de outros módulos
 * @property {EventosModulo} [eventos]
 * @property {Record<string, CampoConfig>} [config]
 * @property {OfflineModulo} [offline]
 * @property {string[]} [precache]
 */

/**
 * Formatação pela empresa da sessão (nucleo/formatar.js). Valor vazio vira "—".
 * @typedef {Object} ApiFormatar
 * @property {(valor: unknown, usuario?: any) => string} data
 * @property {(valor: unknown, usuario?: any) => string} hora
 * @property {(valor: unknown, usuario?: any) => string} dataHora
 * @property {(valor: unknown, usuario?: any) => string} moeda
 * @property {(valor: unknown, casas?: number, usuario?: any) => string} numero
 * @property {(valor: unknown) => string} documento CPF/CNPJ com máscara
 * @property {(usuario?: any) => { locale: string, moeda: string, fuso: string }} regional
 */

/**
 * Utilitários comuns (nucleo/formatar.js).
 * @typedef {Object} ApiUtil
 * @property {(v: unknown) => string} esc texto seguro para HTML
 * @property {(montar: (de: number, ate: number) => any, tamanho?: number) => Promise<any[]>} paginar
 */

/**
 * O que o módulo entrega ao núcleo por Plataforma.definirModulo.
 * As funções de telas/relatorios/qr têm o mesmo nome citado no manifesto.
 * @typedef {Object} ImplementacaoModulo
 * @property {(ctx: CtxModulo) => (void | Promise<void>)} [iniciar]
 * @property {(ctx: CtxModulo) => (void | Promise<void>)} [parar]
 * @property {Record<string, Function>} [telas]
 * @property {Record<string, Function>} [relatorios]
 * @property {Record<string, Function>} [qr]
 * @property {Record<string, Function>} [funcoes] tratadores de evento e outras
 * @property {Record<string, any>} [servicos] um item para cada nome de fornece
 */

/**
 * O que o núcleo entrega a cada módulo. Tudo escopado pelo manifesto: o
 * módulo só emite, ouve, consome, grava e lê o que declarou.
 * @typedef {Object} CtxModulo
 * @property {string} id
 * @property {Readonly<Manifesto>} manifesto
 * @property {(permissao: string) => boolean} pode
 * @property {(chave: string) => string} termo
 * @property {{ nome: () => string, prefixoArquivo: () => string }} marca
 * @property {{ readonly usuario: any, readonly empresa: any, readonly localAtivoId: string, readonly local: { ativoId: string, permitidos: readonly string[] }, readonly modulos: readonly string[] }} contexto
 * @property {ApiFormatar} formatar data, hora, moeda, número e documento pela empresa da sessão
 * @property {Readonly<Record<string, any>>} config
 * @property {{ emitir: (nome: string, dados?: any) => void, ouvir: (nome: string, fn: (dados?: any) => void) => () => void }} eventos
 * @property {(nome: string) => any} servico
 * @property {{ gravar: (tabela: string, operacao: string, payload: any, idRegistro?: any, opcoes?: any) => Promise<any>, ler: (chave: string, consulta: () => any, meta?: any) => Promise<any> }} offline
 * @property {{ from: (tabela: string) => any, rpc: (nome: string, args?: any) => any }} db
 * @property {string[]} avisos avisos de config (valor inválido que caiu no padrão)
 */

/**
 * @typedef {Object} ContratoModulos
 * @property {string[]} [ativos]
 * @property {boolean} [todos]
 * @property {string[] | null} [permissoes]
 * @property {Record<string, string>} [versoesBanco] versão de cada módulo no banco (meu_perfil, 0012)
 */

/**
 * @typedef {Object} BloqueioModulo
 * @property {string} id
 * @property {string} motivo
 */

/**
 * @typedef {Object} ResultadoResolucao
 * @property {string[]} ordem
 * @property {string[]} ativos
 * @property {BloqueioModulo[]} bloqueados
 * @property {string[]} avisos
 */

/**
 * @typedef {Object} ResultadoCarga
 * @property {string[]} carregados
 * @property {BloqueioModulo[]} bloqueados
 * @property {string[]} avisos
 * @property {string[]} arquivos
 */

/**
 * @typedef {Object} ApiModulos
 * @property {(manifesto: Manifesto) => void} registrar
 * @property {() => Manifesto[]} lista
 * @property {(contrato: ContratoModulos | string[], manifestos: Manifesto[]) => ResultadoResolucao} resolver
 * @property {(contrato: ContratoModulos | string[]) => ResultadoResolucao} resolverEGuardar
 * @property {(resolucao: ResultadoResolucao, manifestos: Manifesto[], io: { carregarScript: (src: string, tipo: TipoScriptModulo) => Promise<void>, criarCtx?: (manifesto: Manifesto) => any }) => Promise<ResultadoCarga>} carregar
 * @property {(usuario?: any) => Promise<ResultadoCarga>} garantirCarregados
 * @property {() => Promise<void>} descarregar
 * @property {(id: string, impl: ImplementacaoModulo) => void} definir
 * @property {(id: string) => any} implementacao
 * @property {() => string[]} carregados
 * @property {(manifesto: Manifesto) => CtxModulo} [criarCtx]
 * @property {() => ResultadoResolucao | null} ultimaResolucao
 * @property {() => ResultadoCarga | null} ultimaCarga
 */

/**
 * @typedef {Object} ApiPermissoes
 * @property {(permissao: string, usuario?: any, manifestos?: Manifesto[]) => boolean} pode
 * @property {(acao: string, manifestos?: Manifesto[]) => string | null} traduzirAcao
 * @property {(abaId: string, manifestos?: Manifesto[]) => string | null} traduzirAba
 * @property {(acao: string, usuario?: any) => boolean} podeAcaoLegada
 * @property {(abaId: string, usuario?: any) => boolean} podeVerTela
 * @property {(cargos: string[], manifestos?: Manifesto[]) => string[]} efetivas
 * @property {(manifestos?: Manifesto[]) => Record<string, { abas: string[], acoes: string[], permissoes: string[] }>} matrizTraduzida
 */

/**
 * @typedef {Object} ApiEventos
 * @property {(nome: string, dados?: any) => void} emitir
 * @property {(nome: string, fn: (dados?: any) => void) => () => void} ouvir
 */

/**
 * @typedef {Object} RelatorioResolvido
 * @property {string} id
 * @property {string} tela
 * @property {string} rotulo
 * @property {string} [titulo]
 * @property {FormatoRelatorio} formato
 * @property {EstiloRelatorio} estilo
 * @property {ColetaRelatorio} [coleta]
 * @property {string} permissao
 * @property {string} funcao
 * @property {string} moduloId
 */

/**
 * @typedef {Object} ApiExtensoes
 * @property {(telaId: string) => RelatorioResolvido[]} relatoriosDaTela
 * @property {(container: HTMLElement, telaId: string, aoClicar: (rel: RelatorioResolvido) => void) => void} montarBarra
 * @property {() => { moduloId: string, id: string, rotulo: string, exige_login: boolean, permissao: string | null, funcao: string }[]} qr
 */

/**
 * @typedef {Object} TelaResolvida
 * @property {string} id
 * @property {string} rotulo
 * @property {string} icone
 * @property {number} ordem
 * @property {string} permissao
 * @property {boolean} [operador]
 * @property {string} abrir
 * @property {string[]} [abrirArgs]
 * @property {string} titulo_relatorio
 * @property {string} moduloId
 */

/**
 * @typedef {Object} ApiTelas
 * @property {() => TelaResolvida[]} ordenadas
 * @property {(container: HTMLElement) => void} montarMenu
 * @property {(container: HTMLElement) => void} garantirSecoes
 * @property {() => string | null} primeiraVisivel
 * @property {(telaId: string) => Promise<boolean>} abrir
 */

/**
 * @typedef {Object} SessaoGuardada
 * @property {{ id: string, matricula?: string, nome?: string, cargos_lista?: any, locais_permitidos?: any, obras_permitidas?: any, cargos_nomes?: Record<string, string>, ativo?: boolean }} perfil
 * @property {any} empresa
 * @property {string | null} empresa_id
 * @property {any[] | null} modulos
 * @property {string[] | null} permissoes
 * @property {string | null} versao_minima_app
 * @property {boolean} [operador_plataforma] operador da plataforma (plataforma_usuarios, 0012)
 * @property {Record<string, any>} flags
 * @property {string} gerado_em
 */

/**
 * @typedef {Object} ArmazemSessao
 * @property {(chave: string) => string | null} getItem
 * @property {(chave: string, valor: string) => void} setItem
 * @property {(chave: string) => void} removeItem
 */

/**
 * @typedef {Object} ApiSessao
 * @property {string} CHAVE
 * @property {string} CHAVE_ANTERIOR
 * @property {string} CHAVE_EMPRESA
 * @property {string} CODIGO_EMPRESA_PADRAO
 * @property {(texto: unknown) => string} codigoEmpresa
 * @property {(storage: ArmazemSessao) => string | null} lerEmpresaLembrada
 * @property {(storage: ArmazemSessao, codigo: unknown) => void} lembrarEmpresa
 * @property {(entrada: any) => SessaoGuardada | null} embrulhar
 * @property {(storage: ArmazemSessao, entrada: any) => SessaoGuardada | null} gravar
 * @property {(storage: ArmazemSessao) => SessaoGuardada | null} ler
 * @property {(sessao: SessaoGuardada | null) => any} usuarioDe
 * @property {(usuario?: any) => ContratoModulos} contratoDe
 */

/**
 * @typedef {Object} TextosLocal
 * @property {string} nivel1
 * @property {string} nivel2
 * @property {string} plural
 * @property {string} etiqueta
 * @property {string} consolidado
 * @property {string} selecionada
 * @property {(codigo?: string | null, nome?: string | null) => string} unica
 */

/**
 * @typedef {((chave: string, termos?: Record<string, string> | null) => string) & { textos: (termos?: Record<string, string> | null) => TextosLocal, padrao: Record<string, string> }} TermoFn
 */

/**
 * Nome mostrado na tela, prefixo de arquivo exportado e site do ambiente.
 * Sem argumento, usam a pessoa logada.
 * @typedef {Object} ApiMarca
 * @property {(usuario?: any) => string} nome
 * @property {(usuario?: any) => string} prefixoArquivo
 * @property {() => string} site
 * @property {(usuario?: any) => void} aplicar
 */

/**
 * Estado compartilhado (nucleo/contexto.js). Os nomes antigos do core.js
 * (usuarioLogado, obraAtivaId, cache*) são propriedades de window com get/set.
 * @typedef {Object} ApiContexto
 * @property {(nome: string) => any} ler
 * @property {(nome: string, valor: any) => void} definir
 * @property {any} usuario
 * @property {string} localAtivoId
 * @property {any} empresa empresa da sessão com locale, moeda e fuso preenchidos (null sem login)
 * @property {{ ativoId: string, permitidos: readonly string[] }} local
 * @property {readonly string[]} modulos ids dos módulos ligados
 * @property {boolean} online
 * @property {string | null} versaoApp
 * @property {() => string[]} campos
 */

/**
 * @typedef {Object} ApiNucleo
 * @property {ApiModulos} modulos
 * @property {ApiPermissoes} permissoes
 * @property {ApiSessao} sessao
 * @property {ApiEventos} eventos
 * @property {ApiExtensoes} extensoes
 * @property {ApiTelas} telas
 * @property {(nome: string, moduloId?: string) => Function | null} resolverFuncao
 * @property {(id: string, impl: ImplementacaoModulo) => void} definirModulo
 * @property {{ URL_BASE: string, urlCanonica: (id: string) => string, lerUrl: (search: string) => { id: string, etiquetaAntiga: boolean, mensagem: string, tag: string, nome: string, un: string } }} qr
 * @property {TermoFn} termo
 * @property {ApiFormatar} formatar
 * @property {ApiUtil} util
 * @property {{ listar: (entidade: string, opcoes?: { inativos?: boolean }) => Promise<any[]>, camposExtras: (entidade: string) => Promise<any[]>, montarRegistro: (entidade: string, valores: Record<string, any>, extras: any[]) => { registro: Record<string, any>, erros: string[] }, gravar: (entidade: string, registro: Record<string, any>, id: string | null) => Promise<any>, camposMudados: (antes: any, depois: any) => string[] }} cadastros cadastros comuns do núcleo
 * @property {ApiContexto} [contexto]
 * @property {ApiMarca} marca
 * @property {ApiAnexos} anexos anexos de qualquer registro (Storage privado, 0010)
 * @property {ApiNotificacoes} notificacoes avisos para perfil ou cargo e o sininho (0010)
 * @property {ApiCalendario} calendario feriados e dia útil (0010)
 */

/**
 * Anexos (nucleo/servicos.js). Caminho no Storage:
 * <empresa_id>/<modulo>/<tabela>/<registro>/<arquivo>.
 * @typedef {Object} ApiAnexos
 * @property {(p: { modulo: string, tabela: string, registroId: string | number, arquivo: any }) => Promise<any>} enviar exige rede e nucleo.anexos.enviar
 * @property {(modulo: string, tabela: string, registroId: string | number) => Promise<any[]>} listar anexos ativos do registro
 * @property {(caminho: string, segundos?: number) => Promise<string | null>} url endereço assinado e temporário
 * @property {(id: string) => Promise<any>} inativar nada é apagado
 * @property {(arquivo: any) => string | null} problemaDoArquivo tamanho e tipo, antes de enviar
 * @property {number} LIMITE bytes (10 MB)
 * @property {readonly string[]} TIPOS tipos aceitos
 */

/**
 * Notificações (nucleo/servicos.js).
 * @typedef {Object} ApiNotificacoes
 * @property {() => Promise<any[]>} listar avisos do usuário com "lida", mais novos primeiro (cache offline)
 * @property {(lista: any[]) => number} contarNaoLidas
 * @property {(id: string) => Promise<boolean>} marcarLida exige rede
 * @property {(p: { modulo: string, titulo: string, texto?: string, paraPerfil?: string, paraCargo?: string, link?: any }) => Promise<any>} enviar exige rede e nucleo.notificacoes.enviar
 * @property {(el: any) => Promise<void> | undefined} iniciarSininho
 * @property {() => void} pararSininho
 * @property {() => Promise<void>} atualizarSininho
 */

/**
 * Calendário (nucleo/servicos.js). Mesma regra de public.dia_util.
 * @typedef {Object} ApiCalendario
 * @property {() => Promise<any[]>} feriados feriados ativos da empresa (cache offline)
 * @property {(data: unknown, localId?: string | null) => Promise<boolean>} diaUtil
 * @property {(data: unknown, feriados: any[], localId?: string | null) => boolean} ehDiaUtil sem ler o banco
 */

export {};
