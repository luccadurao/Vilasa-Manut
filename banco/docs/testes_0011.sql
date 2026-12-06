-- =============================================================================
-- testes_0011.sql — conferência da 0011 (isolamento por empresa e módulo),
-- só leitura.
--   psql -1 -v ON_ERROR_STOP=1 -f banco/docs/testes_0011.sql
-- Só SELECT e RAISE. A gravação barrada (outra empresa, módulo desligado,
-- portal QR com a Frota desligada) é provada no scripts/testar-sql-local.sh,
-- etapa 3e.
--
-- 1. Toda tabela public com empresa_id tem a política RESTRITIVA
--    "isolamento", para anon e authenticated, em todos os comandos, com a mesma
--    condição na leitura e na gravação, filtrando app.empresa_atual() e,
--    quando cita módulo, um módulo que existe. Donos conferidos por amostra.
-- 2. Nenhuma política testa nome de cargo (app.tem_cargo).
-- 3. app.modulo_ativo_na e app.isolar_tabela são internas; lancar_horimetro checa o módulo e segue
--    aberta ao portal (anon).
-- 4. estoque.fora_custo no catálogo (pontual: matriz dos manifestos e pares
--    da empresa 1, e paridade perfil a perfil com a regra antiga por nome
--    de cargo).
-- 5. Um perfil por empresa: nenhuma tabela mostra linha de outra empresa, e tabela
--    de módulo desligado não mostra nada.
-- =============================================================================

DO $$
DECLARE
  v_empresa uuid := '00000000-0000-0000-0000-000000000001';
  v_faltou text;
  r record;
  t record;
  v_n integer;
  v_mod text;
  v_tem boolean;
  v_antes boolean;
  v_agora boolean;
  v_ids text[];
  v_viu boolean;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0011_isolamento.sql') THEN
    RAISE EXCEPTION 'a 0011 não está registrada em migracoes_aplicadas';
  END IF;

  -- 1. Política isolamento.
  SELECT string_agg(c.relname, ', ' ORDER BY c.relname) INTO v_faltou
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    AND EXISTS (SELECT 1 FROM pg_attribute a
                WHERE a.attrelid = c.oid AND a.attname = 'empresa_id' AND NOT a.attisdropped)
    AND NOT (
      c.relrowsecurity
      AND EXISTS (
        SELECT 1 FROM pg_policies p
        WHERE p.schemaname = 'public' AND p.tablename = c.relname AND p.policyname = 'isolamento'
          AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'ALL' AND p.roles @> ARRAY['anon', 'authenticated']::name[]
          AND p.qual = p.with_check
          AND p.qual LIKE '%empresa_id = ( SELECT app.empresa_atual()%'
      )
    );
  IF v_faltou IS NOT NULL THEN
    RAISE EXCEPTION 'tabela sem a política isolamento completa: %', v_faltou;
  END IF;

  FOR r IN
    SELECT tablename, substring(qual FROM 'modulo_ativo\(''([a-z_]+)''') AS modulo
    FROM pg_policies WHERE schemaname = 'public' AND policyname = 'isolamento'
  LOOP
    IF r.modulo IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.modulos WHERE id = r.modulo) THEN
      RAISE EXCEPTION 'isolamento de % cita o módulo %, que não existe', r.tablename, r.modulo;
    END IF;
  END LOOP;

  FOR r IN
    SELECT * FROM (VALUES
      ('ordens_servico', 'os'), ('apontamentos_os', 'os'), ('diario_horimetro', 'frota'),
      ('pecas_estoque', 'estoque'), ('itens_os_estoque', 'estoque'), ('notas_fora_do_custo', 'estoque'),
      ('diesel_tanques', 'diesel'), ('diesel_abastecimentos', 'diesel'),
      ('planos_preventiva', 'preventivas'), ('preventiva_listas', 'preventivas'),
      ('admin_auditoria', 'admin'),
      ('equipamentos', NULL), ('perfis_usuarios', NULL), ('locais', NULL), ('pessoas', NULL)
    ) AS v(tabela, modulo)
  LOOP
    SELECT substring(qual FROM 'modulo_ativo\(''([a-z_]+)''') INTO v_mod
    FROM pg_policies WHERE schemaname = 'public' AND tablename = r.tabela AND policyname = 'isolamento';
    IF v_mod IS DISTINCT FROM r.modulo THEN
      RAISE EXCEPTION 'isolamento de % devia exigir o módulo % e exige %', r.tabela, r.modulo, v_mod;
    END IF;
  END LOOP;

  SELECT string_agg(c.relname, ', ' ORDER BY c.relname) INTO v_faltou
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    AND EXISTS (SELECT 1 FROM pg_attribute a
                WHERE a.attrelid = c.oid AND a.attname = 'empresa_id' AND NOT a.attisdropped)
    AND (has_any_column_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE')
         OR has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER'));
  IF v_faltou IS NOT NULL THEN
    RAISE EXCEPTION 'anon tem privilégio em tabela com empresa_id: %', v_faltou;
  END IF;

  -- 2. Sem teste por nome de cargo em política nenhuma.
  SELECT string_agg(schemaname || '.' || tablename || '.' || policyname, ', ') INTO v_faltou
  FROM pg_policies
  WHERE coalesce(qual, '') || coalesce(with_check, '') LIKE '%tem_cargo%';
  IF v_faltou IS NOT NULL THEN
    RAISE EXCEPTION 'política ainda testa nome de cargo: %', v_faltou;
  END IF;
  IF (SELECT count(*) FROM pg_policies WHERE schemaname = 'public'
      AND policyname IN ('diesel_tanques_gerenciar', 'diesel_abastecimentos_gerenciar',
                         'diesel_carregamentos_gerenciar', 'diesel_estoque_diario_gerenciar',
                         'preventiva_estrategias_gerenciar', 'preventiva_pacotes_gerenciar',
                         'preventiva_listas_gerenciar', 'preventiva_lista_tarefas_gerenciar',
                         'preventiva_lista_materiais_gerenciar', 'nfora_gerenciar',
                         'admaud_ver', 'admaud_inserir', 'cfg_alterar')) <> 13 THEN
    RAISE EXCEPTION 'faltam políticas por permissão da 0011';
  END IF;

  -- 3. Portal QR.
  IF has_function_privilege('anon', 'app.modulo_ativo_na(uuid, text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.modulo_ativo_na(uuid, text)', 'EXECUTE')
     OR has_function_privilege('anon', 'app.isolar_tabela(text, text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.isolar_tabela(text, text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'app.modulo_ativo_na e app.isolar_tabela são internas: sem grant ao app';
  END IF;
  IF NOT (SELECT prosecdef AND proconfig @> ARRAY['search_path=""']
          FROM pg_proc WHERE oid = 'app.modulo_ativo_na(uuid, text)'::regprocedure) THEN
    RAISE EXCEPTION 'app.modulo_ativo_na precisa de SECURITY DEFINER e search_path vazio';
  END IF;
  IF position('modulo_ativo_na' IN pg_get_functiondef('public.lancar_horimetro(uuid, numeric, text, timestamptz, uuid)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'lancar_horimetro não checa o módulo';
  END IF;
  IF NOT has_function_privilege('anon', 'public.lancar_horimetro(uuid, numeric, text, timestamptz, uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'lancar_horimetro deixou de estar aberta ao portal';
  END IF;

  -- 4. Catálogo.
  IF NOT EXISTS (SELECT 1 FROM public.permissoes WHERE id = 'estoque.fora_custo' AND modulo_id = 'estoque') THEN
    RAISE EXCEPTION 'falta a permissão estoque.fora_custo';
  END IF;

  -- pontual:inicio
  -- A matriz dos manifestos está em cargo_permissoes da empresa 1.
  WITH esperado(cargo, permissao) AS (
    VALUES
-- <<matriz-traduzida>>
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
-- <<fim-matriz-traduzida>>
  )
  SELECT string_agg(cargo || ':' || permissao, ', ' ORDER BY cargo, permissao)
  INTO v_faltou
  FROM (
    SELECT e.cargo, e.permissao FROM esperado e
    WHERE EXISTS (SELECT 1 FROM public.cargos c WHERE c.empresa_id = v_empresa AND c.codigo = e.cargo)
    EXCEPT
    SELECT cargo_codigo, permissao_id FROM public.cargo_permissoes WHERE empresa_id = v_empresa
  ) f;
  IF v_faltou IS NOT NULL THEN
    RAISE EXCEPTION 'Faltam pares do catálogo na empresa 1: %', v_faltou;
  END IF;

  IF EXISTS (SELECT 1 FROM public.cargos WHERE empresa_id = v_empresa)
     AND (SELECT count(*) FROM public.cargo_permissoes
          WHERE empresa_id = v_empresa AND permissao_id = 'estoque.fora_custo'
            AND cargo_codigo IN ('admin', 'engenheiro', 'pcm')) <> 3 THEN
    RAISE EXCEPTION 'admin, engenheiro e pcm precisam de estoque.fora_custo na empresa 1';
  END IF;
  IF EXISTS (SELECT 1 FROM public.cargo_permissoes
             WHERE permissao_id = 'estoque.fora_custo'
               AND cargo_codigo NOT IN ('admin', 'engenheiro', 'pcm')) THEN
    RAISE EXCEPTION 'estoque.fora_custo foi para cargo que não tinha a regra antiga';
  END IF;

  -- Paridade: para cada perfil com login, a permissão nova dá o mesmo que a
  -- regra antiga por nome de cargo. Ninguém ganha nem perde acesso.
  v_n := 0;
  FOR r IN
    SELECT p.auth_user_id FROM public.perfis_usuarios p
    WHERE coalesce(p.ativo, true) AND p.auth_user_id IS NOT NULL AND p.empresa_id IS NOT NULL
  LOOP
    v_n := v_n + 1;
    PERFORM set_config('request.jwt.claim.sub', r.auth_user_id::text, true);
    FOR t IN
      SELECT * FROM (VALUES
        ('diesel.gerenciar', ARRAY['pcm', 'engenheiro', 'admin']),
        ('preventivas.gerenciar', ARRAY['pcm', 'engenheiro', 'admin']),
        ('estoque.fora_custo', ARRAY['admin', 'engenheiro', 'pcm']),
        ('admin.ver', ARRAY['admin']),
        ('admin.modo_deus', ARRAY['admin'])
      ) AS v(permissao, cargos)
    LOOP
      v_antes := app.tem_cargo(VARIADIC t.cargos);
      v_agora := app.pode(t.permissao);
      IF v_antes IS DISTINCT FROM v_agora THEN
        RAISE EXCEPTION 'perfil %: % dava % pelo cargo e agora dá %',
          r.auth_user_id, t.permissao, v_antes, v_agora;
      END IF;
    END LOOP;
  END LOOP;
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RAISE NOTICE 'testes_0011: paridade cargo × permissão conferida em % perfis', v_n;
  -- pontual:fim

  -- 5. Um perfil por empresa (a política só depende da empresa e do
  --    módulo, não do cargo): só a própria empresa e só módulo ligado.
  --    O perfil escolhido é o de mais acesso (cargo com todas as permissões,
  --    depois quem vê todos os locais), para a conferência ver linhas.
  v_n := 0;
  FOR r IN
    SELECT DISTINCT ON (p.empresa_id) p.auth_user_id, p.empresa_id FROM public.perfis_usuarios p
    WHERE coalesce(p.ativo, true) AND p.auth_user_id IS NOT NULL AND p.empresa_id IS NOT NULL
    ORDER BY p.empresa_id,
      EXISTS (SELECT 1 FROM public.cargos c
              WHERE c.empresa_id = p.empresa_id AND c.todas_permissoes AND coalesce(c.ativo, true)
                AND c.codigo IN (SELECT lower(btrim(x)) FROM jsonb_array_elements_text(coalesce(p.cargos_lista, '[]'::jsonb)) x)) DESC,
      EXISTS (SELECT 1 FROM public.cargo_permissoes cp
              WHERE cp.empresa_id = p.empresa_id AND cp.permissao_id = 'nucleo.todos_locais'
                AND cp.cargo_codigo IN (SELECT lower(btrim(x)) FROM jsonb_array_elements_text(coalesce(p.cargos_lista, '[]'::jsonb)) x)) DESC,
      p.auth_user_id
  LOOP
    v_n := v_n + 1;
    v_viu := false;
    PERFORM set_config('request.jwt.claim.sub', r.auth_user_id::text, true);
    PERFORM set_config('role', 'authenticated', true);
    FOR t IN
      SELECT tablename, substring(qual FROM 'modulo_ativo\(''([a-z_]+)''') AS modulo
      FROM pg_policies WHERE schemaname = 'public' AND policyname = 'isolamento'
      ORDER BY tablename
    LOOP
      CONTINUE WHEN NOT has_any_column_privilege('authenticated', format('public.%I', t.tablename), 'SELECT');
      IF has_column_privilege('authenticated', format('public.%I', t.tablename), 'empresa_id', 'SELECT') THEN
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE empresa_id IS DISTINCT FROM $1)', t.tablename)
          INTO v_tem USING r.empresa_id;
      ELSIF has_column_privilege('authenticated', format('public.%I', t.tablename), 'id', 'SELECT') THEN
        -- Tabela que não mostra empresa_id ao app (perfis_usuarios): pega os
        -- ids que o perfil vê e confere a empresa deles como dono.
        EXECUTE format('SELECT coalesce(array_agg(id::text), ARRAY[]::text[]) FROM public.%I', t.tablename) INTO v_ids;
        PERFORM set_config('role', 'none', true);
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE id::text = ANY ($1) AND empresa_id IS DISTINCT FROM $2)',
                       t.tablename) INTO v_tem USING v_ids, r.empresa_id;
        PERFORM set_config('role', 'authenticated', true);
      ELSE
        v_tem := false;
      END IF;
      IF v_tem THEN
        RAISE EXCEPTION 'perfil % leu linha de outra empresa em %', r.auth_user_id, t.tablename;
      END IF;
      IF t.modulo IS NOT NULL AND NOT v_viu THEN
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I)', t.tablename) INTO v_viu;
      END IF;
      IF t.modulo IS NOT NULL AND NOT app.modulo_ativo(t.modulo) THEN
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I)', t.tablename) INTO v_tem;
        IF v_tem THEN
          RAISE EXCEPTION 'perfil % leu % com o módulo % desligado', r.auth_user_id, t.tablename, t.modulo;
        END IF;
      END IF;
    END LOOP;
    PERFORM set_config('role', 'none', true);
    IF NOT v_viu THEN
      RAISE NOTICE 'testes_0011: o perfil da empresa % não viu linha em tabela de módulo; a conferência dela provou pouco', r.empresa_id;
    END IF;
  END LOOP;
  PERFORM set_config('request.jwt.claim.sub', '', true);
  IF v_n = 0 THEN
    RAISE NOTICE 'testes_0011: sem perfil com login; a leitura por perfil foi pulada';
  END IF;
END $$;
SELECT 'testes_0011 ok' AS resultado;
