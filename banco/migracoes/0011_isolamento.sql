-- =============================================================================
-- 0011_isolamento.sql — plataforma
-- Fase 5 do núcleo: o banco isola sozinho cada empresa e cada módulo.
-- Pré-requisito: 0000 a 0010.
-- Idempotente. Uma transação:
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Reversão: banco/migracoes/reverter/0011_isolamento_reverter.sql
--
-- O que faz:
--   1. Política RESTRITIVA "isolamento" em toda tabela public com empresa_id:
--      a linha só aparece (e só grava) se for da empresa da sessão e, quando
--      a tabela é de um módulo, se o módulo estiver ligado na empresa.
--      Restritiva soma às políticas que já existem com E: ninguém ganha
--      acesso, só perde o que é de outra empresa ou de módulo desligado.
--      O dono de cada tabela vem do bloco <<donos-tabelas>>, gerado de
--      manifesto.tabelas. Tabela com empresa_id sem dono para a migração.
--      app.isolar_tabela(tabela, dono) faz o mesmo numa tabela só, para a
--      migração de um módulo novo (interna, sem grant).
--      As RPCs SECURITY DEFINER não mudam (já filtram pela empresa e o
--      app.exigir já exige o módulo ligado).
--   2. Fim do teste por nome de cargo nas políticas (regra 5), trocado pela
--      permissão que dá o mesmo resultado para os cargos de hoje:
--        diesel_*                gravação  → diesel.gerenciar
--        preventiva_*            gravação  → preventivas.gerenciar
--        notas_fora_do_custo     gravação  → estoque.fora_custo (nova)
--        admin_auditoria         ler       → admin.ver
--        admin_auditoria         gravar    → admin.modo_deus
--        configuracoes_sistema   alterar   → admin.modo_deus
--   3. Portal QR: lancar_horimetro (sem login) recusa com MODULO_DESLIGADO
--      quando a Frota está desligada na empresa da máquina.
--      app.modulo_ativo_na(empresa, modulo) é auxiliar interna, sem grant.
--      qr_equipamento não muda: devolve modulos_ativos e o portal só mostra
--      as ações dos módulos ligados; abrir OS já passa por app.exigir.
--   4. Catálogo gerado pelos manifestos (estoque.fora_custo para admin,
--      engenheiro e pcm, os mesmos cargos de antes).
-- =============================================================================
SET search_path = '';

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0010_servicos_nucleo.sql')
     OR to_regprocedure('app.empresa_atual()') IS NULL
     OR to_regprocedure('app.modulo_ativo(text)') IS NULL
     OR to_regprocedure('app.pode(text)') IS NULL THEN
    RAISE EXCEPTION 'Esquema inesperado: aplique a 0000 a 0010 antes da 0011';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 1. Auxiliar interna: o módulo está ligado nesta empresa? Para o portal
--    sem login, em que a empresa vem da máquina e não da sessão.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.modulo_ativo_na(p_empresa uuid, p_modulo text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.empresa_modulos em
    WHERE em.empresa_id = p_empresa
      AND em.modulo_id = p_modulo
      AND em.ativo
      AND (em.inicio IS NULL OR em.inicio <= CURRENT_DATE)
      AND (em.valido_ate IS NULL OR em.valido_ate >= CURRENT_DATE)
  )
$function$;
REVOKE ALL ON FUNCTION app.modulo_ativo_na(uuid, text) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. app.isolar_tabela(tabela, dono): põe (ou refaz) a política RESTRITIVA
--    "isolamento" numa tabela com empresa_id. Dono 'nucleo' filtra só a
--    empresa; dono módulo filtra a empresa e exige o módulo ligado.
--    Vale também para o anon (sem sessão, empresa_atual é nula: não vê nada).
--    Interna, sem grant: roda só em migração (como app.auditar_tabela).
--    Migração de módulo novo chama: SELECT app.isolar_tabela('public.<tabela>', '<modulo>');
--    (SELECT ...) faz a função rodar uma vez por consulta, não por linha.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.isolar_tabela(p_tabela text, p_dono text)
RETURNS void
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  v_rel regclass := to_regclass(p_tabela);
  v_expr text;
BEGIN
  IF v_rel IS NULL THEN
    RAISE EXCEPTION 'isolar_tabela: a tabela % não existe', p_tabela;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                 WHERE a.attrelid = v_rel AND a.attname = 'empresa_id' AND NOT a.attisdropped) THEN
    RAISE EXCEPTION 'isolar_tabela: % não tem empresa_id', p_tabela;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.modulos m WHERE m.id = p_dono) THEN
    RAISE EXCEPTION 'isolar_tabela: o módulo % não está no catálogo', p_dono;
  END IF;
  IF p_dono = 'nucleo' THEN
    v_expr := 'empresa_id = (SELECT app.empresa_atual())';
  ELSE
    v_expr := format('empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.modulo_ativo(%L))', p_dono);
  END IF;
  EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', v_rel);
  EXECUTE format('DROP POLICY IF EXISTS isolamento ON %s', v_rel);
  EXECUTE format(
    'CREATE POLICY isolamento ON %s AS RESTRICTIVE FOR ALL TO anon, authenticated USING (%s) WITH CHECK (%s)',
    v_rel, v_expr, v_expr);
END
$function$;
REVOKE ALL ON FUNCTION app.isolar_tabela(text, text) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. Dono de cada tabela, gerado dos manifestos.
-- ---------------------------------------------------------------------------
-- <<donos-tabelas>>
-- Gerado por scripts/gerar-catalogo-sql.js a partir de manifesto.tabelas. Não edite à mão.
DROP TABLE IF EXISTS pg_temp.donos_tabelas;
CREATE TEMP TABLE donos_tabelas (tabela text PRIMARY KEY, dono text NOT NULL) ON COMMIT DROP;
INSERT INTO pg_temp.donos_tabelas (tabela, dono) VALUES
  ('admin_auditoria', 'admin'),
  ('anexos', 'nucleo'),
  ('apontamentos_os', 'os'),
  ('ativos', 'nucleo'),
  ('auditoria', 'nucleo'),
  ('campos_extras', 'nucleo'),
  ('cargo_permissoes', 'nucleo'),
  ('cargos', 'nucleo'),
  ('centros_custo', 'nucleo'),
  ('configuracoes_plataforma', 'nucleo'),
  ('configuracoes_sistema', 'nucleo'),
  ('diario_horimetro', 'frota'),
  ('diesel_abastecimentos', 'diesel'),
  ('diesel_carregamentos', 'diesel'),
  ('diesel_estoque_diario', 'diesel'),
  ('diesel_tanques', 'diesel'),
  ('empresa_modulos', 'nucleo'),
  ('empresa_modulos_historico', 'nucleo'),
  ('empresas', 'nucleo'),
  ('equipamentos', 'nucleo'),
  ('equipamentos_historico', 'nucleo'),
  ('execucoes_preventiva', 'preventivas'),
  ('feriados', 'nucleo'),
  ('itens_os_estoque', 'estoque'),
  ('locais', 'nucleo'),
  ('locais_niveis', 'nucleo'),
  ('lotes_estoque', 'estoque'),
  ('migracoes_aplicadas', 'nucleo'),
  ('modulos', 'nucleo'),
  ('movimentacoes_almoxarifado', 'estoque'),
  ('notas_fora_do_custo', 'estoque'),
  ('notificacoes', 'nucleo'),
  ('notificacoes_lidas', 'nucleo'),
  ('numeracoes', 'nucleo'),
  ('obras', 'nucleo'),
  ('obras_base', 'nucleo'),
  ('ordens_servico', 'os'),
  ('os_pecas_previstas', 'os'),
  ('parceiros', 'nucleo'),
  ('pecas_estoque', 'estoque'),
  ('perfis_usuarios', 'nucleo'),
  ('permissoes', 'nucleo'),
  ('pessoas', 'nucleo'),
  ('planos_preventiva', 'preventivas'),
  ('plataforma_usuarios', 'nucleo'),
  ('preventiva_estrategias', 'preventivas'),
  ('preventiva_lista_materiais', 'preventivas'),
  ('preventiva_lista_tarefas', 'preventivas'),
  ('preventiva_listas', 'preventivas'),
  ('preventiva_pacotes', 'preventivas'),
  ('servicos_almoxarifado', 'estoque'),
  ('tipos_ativo', 'nucleo'),
  ('turnos', 'nucleo'),
  ('unidades_medida', 'nucleo');
-- <<fim-donos-tabelas>>

-- ---------------------------------------------------------------------------
-- 4. Política "isolamento" em toda tabela public com empresa_id, pelo dono.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  r record;
  v_sem_dono text;
  v_dono_invalido text;
BEGIN
  SELECT string_agg(c.relname, ', ' ORDER BY c.relname) INTO v_sem_dono
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    AND EXISTS (SELECT 1 FROM pg_attribute a
                WHERE a.attrelid = c.oid AND a.attname = 'empresa_id' AND NOT a.attisdropped)
    AND NOT EXISTS (SELECT 1 FROM pg_temp.donos_tabelas d WHERE d.tabela = c.relname);
  IF v_sem_dono IS NOT NULL THEN
    RAISE EXCEPTION 'Tabela com empresa_id sem dono em manifesto.tabelas: %', v_sem_dono;
  END IF;

  SELECT string_agg(DISTINCT d.dono, ', ') INTO v_dono_invalido
  FROM pg_temp.donos_tabelas d
  WHERE NOT EXISTS (SELECT 1 FROM public.modulos m WHERE m.id = d.dono);
  IF v_dono_invalido IS NOT NULL THEN
    RAISE EXCEPTION 'Dono de tabela que não está em public.modulos: %', v_dono_invalido;
  END IF;

  FOR r IN
    SELECT c.relname AS tabela, d.dono
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_temp.donos_tabelas d ON d.tabela = c.relname
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
      AND EXISTS (SELECT 1 FROM pg_attribute a
                  WHERE a.attrelid = c.oid AND a.attname = 'empresa_id' AND NOT a.attisdropped)
    ORDER BY c.relname
  LOOP
    PERFORM app.isolar_tabela(format('public.%I', r.tabela), r.dono);
  END LOOP;
END $$;

DROP TABLE IF EXISTS pg_temp.donos_tabelas;

-- ---------------------------------------------------------------------------
-- 5. Antes de trocar cargo por permissão: a troca não pode ampliar acesso.
--    Se a empresa deu uma destas permissões a cargo fora da regra antiga,
--    a migração para (tire o par ou confirme com o Lucca antes).
--    Só na primeira aplicação: depois dela, os cargos são configuráveis e a
--    reaplicação não pode parar por isso.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_amplia text;
BEGIN
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0011_isolamento.sql') THEN
    RETURN;
  END IF;
  SELECT string_agg(DISTINCT cp.empresa_id || ':' || cp.cargo_codigo || ':' || cp.permissao_id, ', ') INTO v_amplia
  FROM public.cargo_permissoes cp
  JOIN (VALUES
    ('diesel.gerenciar', ARRAY['pcm', 'engenheiro', 'admin']),
    ('preventivas.gerenciar', ARRAY['pcm', 'engenheiro', 'admin']),
    ('admin.ver', ARRAY['admin']),
    ('admin.modo_deus', ARRAY['admin'])
  ) AS r(permissao, cargos) ON r.permissao = cp.permissao_id
  WHERE NOT (cp.cargo_codigo = ANY (r.cargos));
  IF v_amplia IS NULL THEN
    SELECT string_agg(c.empresa_id || ':' || c.codigo || ':todas_permissoes', ', ') INTO v_amplia
    FROM public.cargos c
    WHERE c.todas_permissoes AND c.codigo <> 'admin';
  END IF;
  IF v_amplia IS NOT NULL THEN
    RAISE EXCEPTION 'A 0011 ampliaria acesso (empresa:cargo:permissão): %. Tire o par ou confirme antes de aplicar.', v_amplia;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 6. Permissão no lugar do nome do cargo. A leitura continua como estava
--    (perfil ativo), agora com a empresa e o módulo pela política acima.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['diesel_tanques', 'diesel_abastecimentos', 'diesel_carregamentos', 'diesel_estoque_diario'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_ins', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_gerenciar', t);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I AS PERMISSIVE FOR ALL TO authenticated '
      'USING ((SELECT app.pode(''diesel.gerenciar''))) WITH CHECK ((SELECT app.pode(''diesel.gerenciar'')))',
      t || '_gerenciar', t);
  END LOOP;

  FOREACH t IN ARRAY ARRAY['preventiva_estrategias', 'preventiva_pacotes', 'preventiva_listas',
                           'preventiva_lista_tarefas', 'preventiva_lista_materiais'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_w', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_gerenciar', t);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I AS PERMISSIVE FOR ALL TO authenticated '
      'USING ((SELECT app.pode(''preventivas.gerenciar''))) WITH CHECK ((SELECT app.pode(''preventivas.gerenciar'')))',
      t || '_gerenciar', t);
  END LOOP;
END $$;

DROP POLICY IF EXISTS nfora_all ON public.notas_fora_do_custo;
DROP POLICY IF EXISTS nfora_gerenciar ON public.notas_fora_do_custo;
CREATE POLICY nfora_gerenciar ON public.notas_fora_do_custo AS PERMISSIVE FOR ALL TO authenticated
  USING ((SELECT app.pode('estoque.fora_custo'))) WITH CHECK ((SELECT app.pode('estoque.fora_custo')));

DROP POLICY IF EXISTS admaud_sel ON public.admin_auditoria;
DROP POLICY IF EXISTS admaud_ins ON public.admin_auditoria;
DROP POLICY IF EXISTS admaud_ver ON public.admin_auditoria;
DROP POLICY IF EXISTS admaud_inserir ON public.admin_auditoria;
CREATE POLICY admaud_ver ON public.admin_auditoria AS PERMISSIVE FOR SELECT TO authenticated
  USING ((SELECT app.pode('admin.ver')));
CREATE POLICY admaud_inserir ON public.admin_auditoria AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK ((SELECT app.pode('admin.modo_deus')));

DROP POLICY IF EXISTS cfg_upd_admin ON public.configuracoes_sistema;
DROP POLICY IF EXISTS cfg_alterar ON public.configuracoes_sistema;
CREATE POLICY cfg_alterar ON public.configuracoes_sistema AS PERMISSIVE FOR UPDATE TO authenticated
  USING ((SELECT app.pode('admin.modo_deus'))) WITH CHECK ((SELECT app.pode('admin.modo_deus')));

-- ---------------------------------------------------------------------------
-- 7. Portal QR: leitura sem login só com a Frota ligada na empresa da máquina.
--    Texto da 0003 com a checagem do módulo logo depois de achar a máquina.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.lancar_horimetro(
  p_equipamento uuid,
  p_leitura numeric,
  p_operador text DEFAULT ''::text,
  p_registrado_em timestamptz DEFAULT NULL,
  p_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_eq public.equipamentos%rowtype;
  v_id uuid := coalesce(p_id, gen_random_uuid());
  v_op text := left(btrim(coalesce(p_operador, '')), 80);
  v_quando timestamptz := least(coalesce(p_registrado_em, now()), now());
  v_ultimo timestamptz; v_limite numeric; v_atual numeric; v_med text;
BEGIN
  IF p_equipamento IS NULL OR p_leitura IS NULL OR p_leitura <= 0 THEN
    RAISE EXCEPTION 'LEITURA_INVALIDA: informe a leitura do painel.' USING ERRCODE = 'P0001';
  END IF;
  IF v_op = '' THEN RAISE EXCEPTION 'OPERADOR_OBRIGATORIO: informe matrícula ou nome.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM public.diario_horimetro WHERE id = v_id) THEN
    RETURN jsonb_build_object('ok', true, 'duplicado', true);
  END IF;
  SELECT * INTO v_eq FROM public.equipamentos WHERE id = p_equipamento FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'EQUIPAMENTO_NAO_ENCONTRADO' USING ERRCODE = 'P0001'; END IF;
  IF NOT app.modulo_ativo_na(v_eq.empresa_id, 'frota') THEN
    RAISE EXCEPTION 'MODULO_DESLIGADO: o lançamento de leitura não está ligado para esta empresa.' USING ERRCODE = 'P0001';
  END IF;
  v_med := CASE WHEN upper(coalesce(v_eq.unidade_medida, 'H')) = 'KM' THEN 'KM' ELSE 'H' END;
  v_limite := app.limite_salto_da_empresa(v_eq.unidade_medida, v_eq.horimetro_atualizado_em, v_quando, v_eq.empresa_id);
  v_atual := coalesce(v_eq.horimetro_atual, 0);
  SELECT max(registrado_em) INTO v_ultimo
    FROM public.diario_horimetro
   WHERE equipamento_id = p_equipamento AND empresa_id = v_eq.empresa_id AND medidor = v_med;

  IF v_atual > 0 AND p_leitura < v_atual THEN
    IF v_ultimo IS NOT NULL AND v_quando < v_ultimo THEN
      INSERT INTO public.diario_horimetro
        (id, equipamento_id, leitura, operador_nome, registrado_em, medidor, empresa_id)
      VALUES (v_id, p_equipamento, p_leitura, v_op, v_quando, v_med, v_eq.empresa_id);
      RETURN jsonb_build_object('ok', true, 'atrasado', true, 'horimetro_atual', v_atual);
    END IF;
    RAISE EXCEPTION 'LEITURA_MENOR: a leitura % é menor que a atual (%).', p_leitura, v_atual USING ERRCODE = 'P0001';
  END IF;
  IF v_atual > 0 AND (p_leitura - v_atual) > v_limite THEN
    RAISE EXCEPTION 'SALTO_ALTO: desde a última leitura o máximo possível seria subir % (subiu %).',
      round(v_limite, 1), round(p_leitura - v_atual, 1) USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.diario_horimetro
    (id, equipamento_id, leitura, operador_nome, registrado_em, medidor, empresa_id)
  VALUES (v_id, p_equipamento, p_leitura, v_op, v_quando, v_med, v_eq.empresa_id);
  UPDATE public.equipamentos
     SET horimetro_atual = p_leitura, horimetro_atualizado_em = v_quando
   WHERE id = p_equipamento AND empresa_id = v_eq.empresa_id;
  RETURN jsonb_build_object('ok', true, 'horimetro_atual', p_leitura);
END
$function$;

REVOKE ALL ON FUNCTION public.lancar_horimetro(uuid, numeric, text, timestamptz, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lancar_horimetro(uuid, numeric, text, timestamptz, uuid) TO anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8. Catálogo gerado pelos manifestos.
-- ---------------------------------------------------------------------------
-- <<catalogo-gerado>>
-- Gerado por scripts/gerar-catalogo-sql.js a partir dos manifestos. Não edite à mão.
-- Fotografa as permissões que já existiam, para saber quais são novas.
DROP TABLE IF EXISTS pg_temp.catalogo_permissoes_antes;
CREATE TEMP TABLE catalogo_permissoes_antes ON COMMIT DROP AS SELECT id FROM public.permissoes;

INSERT INTO public.modulos (id, nome, categoria, obrigatorio, depende, versao_atual, estagio) VALUES
  ('admin', 'Administração', 'plataforma', true, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('diesel', 'Diesel', 'manutencao', false, ARRAY['frota', 'nucleo']::text[], '1.0.0', 'estavel'),
  ('estoque', 'Almoxarifado', 'suprimentos', false, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('frota', 'Frota & QR', 'manutencao', false, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('nucleo', 'Núcleo', 'plataforma', true, ARRAY[]::text[], '1.0.0', 'estavel'),
  ('os', 'Ordens & REP', 'manutencao', false, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('painel', 'Indicadores', 'manutencao', false, ARRAY['nucleo', 'os']::text[], '1.0.0', 'estavel'),
  ('preventivas', 'Preventivas (SAP PM)', 'manutencao', false, ARRAY['frota', 'nucleo', 'os']::text[], '1.0.0', 'estavel')
ON CONFLICT (id) DO UPDATE SET
  nome = EXCLUDED.nome,
  categoria = EXCLUDED.categoria,
  obrigatorio = EXCLUDED.obrigatorio,
  depende = EXCLUDED.depende,
  versao_atual = EXCLUDED.versao_atual,
  estagio = EXCLUDED.estagio;

INSERT INTO public.permissoes (id, modulo_id, descricao) VALUES
  ('admin.modo_deus', 'admin', 'Editar tabelas no Controle Mestre'),
  ('admin.usuarios', 'admin', 'Gerir usuários e obras'),
  ('admin.ver', 'admin', 'Ver a administração'),
  ('diesel.gerenciar', 'diesel', 'Lançar, aceitar e conciliar diesel'),
  ('diesel.ver', 'diesel', 'Ver estoque, consumo e abastecimentos'),
  ('estoque.baixar', 'estoque', 'Dar baixa de peças'),
  ('estoque.catalogo', 'estoque', 'Cadastrar e editar o catálogo'),
  ('estoque.entrada', 'estoque', 'Lançar nota fiscal de entrada'),
  ('estoque.fora_custo', 'estoque', 'Marcar notas fora do custo'),
  ('estoque.ver', 'estoque', 'Ver o almoxarifado'),
  ('frota.gerenciar', 'frota', 'Cadastrar, editar, transferir e corrigir leitura'),
  ('frota.lancar_leitura', 'frota', 'Lançar horímetro ou quilometragem pelo QR'),
  ('frota.ver', 'frota', 'Ver a frota, o ciclo de vida e as etiquetas QR'),
  ('nucleo.anexos.enviar', 'nucleo', 'Enviar e inativar anexos'),
  ('nucleo.anexos.ver', 'nucleo', 'Ver e baixar anexos (fotos e documentos)'),
  ('nucleo.auditoria.ver', 'nucleo', 'Ver o histórico de alterações (quem mudou o quê)'),
  ('nucleo.cadastros.editar', 'nucleo', 'Criar, editar e inativar os cadastros comuns'),
  ('nucleo.cadastros.ver', 'nucleo', 'Ver os cadastros comuns (pessoas, parceiros, centros de custo, unidades)'),
  ('nucleo.notificacoes.enviar', 'nucleo', 'Enviar avisos para pessoas e cargos'),
  ('nucleo.todos_locais', 'nucleo', 'Ver e lançar em todos os locais da empresa'),
  ('os.abrir', 'os', 'Abrir ordem de serviço'),
  ('os.classificar_rep', 'os', 'Classificar a falha e fazer a triagem do PCM'),
  ('os.executar', 'os', 'Executar, assumir e concluir ordem de serviço'),
  ('os.ver', 'os', 'Ver ordens de serviço e o quadro REP'),
  ('painel.ver', 'painel', 'Ver os indicadores'),
  ('preventivas.gerar_os', 'preventivas', 'Gerar ordem de serviço a partir do plano'),
  ('preventivas.gerenciar', 'preventivas', 'Criar e editar estratégias, listas e planos'),
  ('preventivas.ver', 'preventivas', 'Ver planos e a projeção'),
  ('relatorios.exportar', 'nucleo', 'Exportar e imprimir os relatórios da tela atual')
ON CONFLICT (id) DO UPDATE SET modulo_id = EXCLUDED.modulo_id, descricao = EXCLUDED.descricao;

-- Cargos padrão: o par entra só se a permissão é nova (não existia antes
-- deste bloco) ou se o cargo ainda não tem par nenhum (cargo recém-criado).
-- Par que a empresa tirou de propósito não volta numa migração futura.
INSERT INTO public.cargo_permissoes (empresa_id, cargo_codigo, permissao_id)
SELECT c.empresa_id, v.cargo, v.permissao
FROM (VALUES
  ('admin', 'admin.modo_deus'),
  ('admin', 'admin.usuarios'),
  ('admin', 'admin.ver'),
  ('admin', 'diesel.gerenciar'),
  ('admin', 'diesel.ver'),
  ('admin', 'estoque.baixar'),
  ('admin', 'estoque.catalogo'),
  ('admin', 'estoque.entrada'),
  ('admin', 'estoque.fora_custo'),
  ('admin', 'estoque.ver'),
  ('admin', 'frota.gerenciar'),
  ('admin', 'frota.lancar_leitura'),
  ('admin', 'frota.ver'),
  ('admin', 'nucleo.anexos.enviar'),
  ('admin', 'nucleo.anexos.ver'),
  ('admin', 'nucleo.auditoria.ver'),
  ('admin', 'nucleo.cadastros.editar'),
  ('admin', 'nucleo.cadastros.ver'),
  ('admin', 'nucleo.notificacoes.enviar'),
  ('admin', 'nucleo.todos_locais'),
  ('admin', 'os.abrir'),
  ('admin', 'os.classificar_rep'),
  ('admin', 'os.executar'),
  ('admin', 'os.ver'),
  ('admin', 'painel.ver'),
  ('admin', 'preventivas.gerar_os'),
  ('admin', 'preventivas.gerenciar'),
  ('admin', 'preventivas.ver'),
  ('admin', 'relatorios.exportar'),
  ('almoxarife', 'estoque.baixar'),
  ('almoxarife', 'estoque.catalogo'),
  ('almoxarife', 'estoque.entrada'),
  ('almoxarife', 'estoque.ver'),
  ('almoxarife', 'frota.ver'),
  ('almoxarife', 'nucleo.anexos.enviar'),
  ('almoxarife', 'nucleo.anexos.ver'),
  ('almoxarife', 'os.ver'),
  ('almoxarife', 'relatorios.exportar'),
  ('encarregado', 'nucleo.anexos.ver'),
  ('encarregado', 'os.abrir'),
  ('encarregado', 'os.ver'),
  ('engenheiro', 'diesel.gerenciar'),
  ('engenheiro', 'diesel.ver'),
  ('engenheiro', 'estoque.baixar'),
  ('engenheiro', 'estoque.catalogo'),
  ('engenheiro', 'estoque.entrada'),
  ('engenheiro', 'estoque.fora_custo'),
  ('engenheiro', 'estoque.ver'),
  ('engenheiro', 'frota.gerenciar'),
  ('engenheiro', 'frota.lancar_leitura'),
  ('engenheiro', 'frota.ver'),
  ('engenheiro', 'nucleo.anexos.enviar'),
  ('engenheiro', 'nucleo.anexos.ver'),
  ('engenheiro', 'nucleo.cadastros.ver'),
  ('engenheiro', 'nucleo.notificacoes.enviar'),
  ('engenheiro', 'nucleo.todos_locais'),
  ('engenheiro', 'os.abrir'),
  ('engenheiro', 'os.classificar_rep'),
  ('engenheiro', 'os.executar'),
  ('engenheiro', 'os.ver'),
  ('engenheiro', 'painel.ver'),
  ('engenheiro', 'preventivas.gerar_os'),
  ('engenheiro', 'preventivas.gerenciar'),
  ('engenheiro', 'preventivas.ver'),
  ('engenheiro', 'relatorios.exportar'),
  ('gestor', 'diesel.ver'),
  ('gestor', 'estoque.ver'),
  ('gestor', 'frota.ver'),
  ('gestor', 'nucleo.anexos.ver'),
  ('gestor', 'nucleo.cadastros.ver'),
  ('gestor', 'nucleo.notificacoes.enviar'),
  ('gestor', 'nucleo.todos_locais'),
  ('gestor', 'os.ver'),
  ('gestor', 'painel.ver'),
  ('gestor', 'preventivas.ver'),
  ('gestor', 'relatorios.exportar'),
  ('mecanico', 'estoque.ver'),
  ('mecanico', 'frota.lancar_leitura'),
  ('mecanico', 'nucleo.anexos.enviar'),
  ('mecanico', 'nucleo.anexos.ver'),
  ('mecanico', 'os.abrir'),
  ('mecanico', 'os.executar'),
  ('mecanico', 'os.ver'),
  ('mecanico', 'preventivas.ver'),
  ('pcm', 'diesel.gerenciar'),
  ('pcm', 'diesel.ver'),
  ('pcm', 'estoque.fora_custo'),
  ('pcm', 'estoque.ver'),
  ('pcm', 'frota.gerenciar'),
  ('pcm', 'frota.ver'),
  ('pcm', 'nucleo.anexos.enviar'),
  ('pcm', 'nucleo.anexos.ver'),
  ('pcm', 'nucleo.cadastros.ver'),
  ('pcm', 'nucleo.notificacoes.enviar'),
  ('pcm', 'os.abrir'),
  ('pcm', 'os.classificar_rep'),
  ('pcm', 'os.executar'),
  ('pcm', 'os.ver'),
  ('pcm', 'painel.ver'),
  ('pcm', 'preventivas.gerar_os'),
  ('pcm', 'preventivas.gerenciar'),
  ('pcm', 'preventivas.ver'),
  ('pcm', 'relatorios.exportar')
) AS v(cargo, permissao)
JOIN public.cargos c ON c.codigo = v.cargo
WHERE v.permissao NOT IN (SELECT id FROM pg_temp.catalogo_permissoes_antes)
   OR NOT EXISTS (
     SELECT 1 FROM public.cargo_permissoes x
     WHERE x.empresa_id = c.empresa_id AND x.cargo_codigo = c.codigo
   )
ON CONFLICT (empresa_id, cargo_codigo, permissao_id) DO NOTHING;

DROP TABLE IF EXISTS pg_temp.catalogo_permissoes_antes;
-- <<fim-catalogo-gerado>>

-- ---------------------------------------------------------------------------
-- Registro e conferência final.
-- ---------------------------------------------------------------------------
INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)
VALUES ('plataforma', NULL, '0011_isolamento.sql', md5('0011_isolamento.sql'), current_user)
ON CONFLICT (escopo, arquivo) DO NOTHING;

DO $$
DECLARE
  v_faltou text;
BEGIN
  SELECT string_agg(c.relname, ', ' ORDER BY c.relname) INTO v_faltou
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    AND EXISTS (SELECT 1 FROM pg_attribute a
                WHERE a.attrelid = c.oid AND a.attname = 'empresa_id' AND NOT a.attisdropped)
    AND NOT EXISTS (SELECT 1 FROM pg_policies p
                    WHERE p.schemaname = 'public' AND p.tablename = c.relname
                      AND p.policyname = 'isolamento' AND p.permissive = 'RESTRICTIVE');
  IF v_faltou IS NOT NULL THEN
    RAISE EXCEPTION 'tabela sem a política isolamento: %', v_faltou;
  END IF;
  SELECT string_agg(schemaname || '.' || tablename || '.' || policyname, ', ') INTO v_faltou
  FROM pg_policies
  WHERE coalesce(qual, '') || coalesce(with_check, '') LIKE '%tem_cargo%';
  IF v_faltou IS NOT NULL THEN
    RAISE EXCEPTION 'política ainda testa nome de cargo: %', v_faltou;
  END IF;
  IF has_function_privilege('anon', 'app.modulo_ativo_na(uuid, text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.modulo_ativo_na(uuid, text)', 'EXECUTE')
     OR has_function_privilege('anon', 'app.isolar_tabela(text, text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.isolar_tabela(text, text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'app.modulo_ativo_na e app.isolar_tabela são internas: sem grant ao app';
  END IF;
END $$;
