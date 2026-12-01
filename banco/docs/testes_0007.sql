-- =============================================================================
-- testes_0007.sql — conferência da 0007 (permissões sem nome de cargo), só leitura.
-- Rode depois da migração, como o papel que a aplicou:
--   psql -1 -v ON_ERROR_STOP=1 -f banco/docs/testes_0007.sql
-- Não há INSERT, UPDATE, DELETE nem DDL: só SELECT e RAISE se divergir.
--
-- 1. app.avaliar_permissao e app.local_ok não citam nome de cargo.
-- 2. O cargo admin da empresa 1 tem todas_permissoes.
-- 3. A matriz dos manifestos (bloco marcado, conferido pelo validador) está
--    em cargo_permissoes da empresa 1. Empresa pode ter par a mais.
-- 4. nucleo.todos_locais: admin, engenheiro e gestor têm; pcm e mecânico não.
-- 5. Com um perfil da empresa 1 personificado: cada cargo responde em
--    app.avaliar_permissao igual a "todas_permissoes ou par gravado", e o
--    cargo com todas_permissoes passa em toda permissão de módulo ativo.
-- 6. meu_perfil devolve cargos_nomes; categoria aceita comercial e financeiro.
-- =============================================================================

DO $$
DECLARE
  v_empresa uuid := '00000000-0000-0000-0000-000000000001';
  v_faltou text;
  v_auth uuid;
  v_esperado boolean;
  r record;
  perm record;
BEGIN
  IF position('''admin''' IN pg_get_functiondef('app.avaliar_permissao(text, text[])'::regprocedure)) > 0 THEN
    RAISE EXCEPTION 'app.avaliar_permissao ainda cita o cargo admin';
  END IF;
  IF position('todas_permissoes' IN pg_get_functiondef('app.avaliar_permissao(text, text[])'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'app.avaliar_permissao não lê cargos.todas_permissoes';
  END IF;
  IF position('''engenheiro''' IN pg_get_functiondef('app.local_ok(uuid)'::regprocedure)) > 0
     OR position('''gestor''' IN pg_get_functiondef('app.local_ok(uuid)'::regprocedure)) > 0
     OR position('nucleo.todos_locais' IN pg_get_functiondef('app.local_ok(uuid)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'app.local_ok precisa usar só nucleo.todos_locais';
  END IF;
  IF position('cargos_nomes' IN pg_get_functiondef('public.meu_perfil()'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'meu_perfil não devolve cargos_nomes';
  END IF;
  IF position('financeiro' IN (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'modulos_categoria_chk')) = 0 THEN
    RAISE EXCEPTION 'modulos.categoria não aceita financeiro';
  END IF;
  IF has_function_privilege('anon', 'public.meu_perfil()', 'EXECUTE')
     OR has_function_privilege('anon', 'app.local_ok(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.avaliar_permissao(text, text[])', 'EXECUTE') THEN
    RAISE EXCEPTION 'privilégio indevido depois da 0007';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0007_permissoes_sem_cargo.sql') THEN
    RAISE EXCEPTION '0007 não registrada em migracoes_aplicadas';
  END IF;

  -- Daqui em diante os dados podem mudar depois (a empresa tira um par, uma
  -- migração de catálogo nova muda a matriz): só vale logo depois da 0007.
  -- pontual:inicio
  -- Empresa criada depois da 0007 recebe os cargos no provisionamento
  -- (skill provisionar-cliente); aqui só a empresa 1 é conferida.
  IF NOT EXISTS (
    SELECT 1 FROM public.cargos WHERE empresa_id = v_empresa AND codigo = 'admin' AND todas_permissoes
  ) THEN
    RAISE EXCEPTION 'o admin da empresa 1 não tem todas_permissoes';
  END IF;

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
    ('admin', 'estoque.ver'),
    ('admin', 'frota.gerenciar'),
    ('admin', 'frota.lancar_leitura'),
    ('admin', 'frota.ver'),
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
    ('almoxarife', 'os.ver'),
    ('almoxarife', 'relatorios.exportar'),
    ('encarregado', 'os.abrir'),
    ('encarregado', 'os.ver'),
    ('engenheiro', 'diesel.gerenciar'),
    ('engenheiro', 'diesel.ver'),
    ('engenheiro', 'estoque.baixar'),
    ('engenheiro', 'estoque.catalogo'),
    ('engenheiro', 'estoque.entrada'),
    ('engenheiro', 'estoque.ver'),
    ('engenheiro', 'frota.gerenciar'),
    ('engenheiro', 'frota.lancar_leitura'),
    ('engenheiro', 'frota.ver'),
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
    ('gestor', 'nucleo.todos_locais'),
    ('gestor', 'os.ver'),
    ('gestor', 'painel.ver'),
    ('gestor', 'preventivas.ver'),
    ('gestor', 'relatorios.exportar'),
    ('mecanico', 'estoque.ver'),
    ('mecanico', 'frota.lancar_leitura'),
    ('mecanico', 'os.abrir'),
    ('mecanico', 'os.executar'),
    ('mecanico', 'os.ver'),
    ('mecanico', 'preventivas.ver'),
    ('pcm', 'diesel.gerenciar'),
    ('pcm', 'diesel.ver'),
    ('pcm', 'estoque.ver'),
    ('pcm', 'frota.gerenciar'),
    ('pcm', 'frota.ver'),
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
    SELECT cargo, permissao FROM esperado
    EXCEPT
    SELECT cargo_codigo, permissao_id FROM public.cargo_permissoes WHERE empresa_id = v_empresa
  ) f;
  IF v_faltou IS NOT NULL THEN
    RAISE EXCEPTION 'Faltam pares do catálogo na empresa 1: %', v_faltou;
  END IF;

  IF (SELECT count(*) FROM public.cargo_permissoes
      WHERE empresa_id = v_empresa AND permissao_id = 'nucleo.todos_locais'
        AND cargo_codigo IN ('admin', 'engenheiro', 'gestor')) <> 3 THEN
    RAISE EXCEPTION 'admin, engenheiro e gestor precisam de nucleo.todos_locais';
  END IF;
  IF EXISTS (SELECT 1 FROM public.cargo_permissoes
             WHERE empresa_id = v_empresa AND permissao_id = 'nucleo.todos_locais'
               AND cargo_codigo IN ('pcm', 'mecanico', 'encarregado', 'almoxarife')) THEN
    RAISE EXCEPTION 'pcm, mecânico, encarregado ou almoxarife ganharam nucleo.todos_locais';
  END IF;

  -- 5. Personifica um perfil da empresa 1 (sem gravar nada) para app.empresa_atual.
  SELECT p.auth_user_id INTO v_auth
  FROM public.perfis_usuarios p
  WHERE p.empresa_id = v_empresa AND coalesce(p.ativo, true) AND p.auth_user_id IS NOT NULL
  LIMIT 1;
  IF v_auth IS NOT NULL THEN
    PERFORM set_config('request.jwt.claim.sub', v_auth::text, true);
    FOR r IN SELECT codigo, todas_permissoes FROM public.cargos WHERE empresa_id = v_empresa AND coalesce(ativo, true) LOOP
      FOR perm IN SELECT id, modulo_id FROM public.permissoes LOOP
        v_esperado := app.modulo_ativo(perm.modulo_id) AND (
          r.todas_permissoes OR EXISTS (
            SELECT 1 FROM public.cargo_permissoes cp
            WHERE cp.empresa_id = v_empresa AND cp.cargo_codigo = r.codigo AND cp.permissao_id = perm.id
          )
        );
        IF app.avaliar_permissao(perm.id, ARRAY[r.codigo]) IS DISTINCT FROM v_esperado THEN
          RAISE EXCEPTION 'app.avaliar_permissao divergiu: cargo %, permissão %', r.codigo, perm.id;
        END IF;
      END LOOP;
    END LOOP;
    IF app.avaliar_permissao('nucleo.todos_locais', ARRAY['mecanico']) THEN
      RAISE EXCEPTION 'mecânico passou em nucleo.todos_locais';
    END IF;
    IF NOT app.avaliar_permissao('nucleo.todos_locais', ARRAY['engenheiro']) THEN
      RAISE EXCEPTION 'engenheiro perdeu nucleo.todos_locais';
    END IF;
    IF app.avaliar_permissao('admin.modo_deus', ARRAY['ADMIN-FALSO']) THEN
      RAISE EXCEPTION 'cargo inexistente passou';
    END IF;
    PERFORM set_config('request.jwt.claim.sub', '', true);
  ELSE
    RAISE NOTICE 'testes_0007: sem perfil com login na empresa 1; a parte personificada foi pulada';
  END IF;

  -- Ninguém ganha nem perde "todos os locais": a regra nova (permissão) dá o
  -- mesmo que a antiga (nome do cargo, 0004) para cada perfil com login.
  FOR r IN
    SELECT p.auth_user_id, p.cargos_lista
    FROM public.perfis_usuarios p
    WHERE coalesce(p.ativo, true) AND p.auth_user_id IS NOT NULL AND p.empresa_id IS NOT NULL
  LOOP
    PERFORM set_config('request.jwt.claim.sub', r.auth_user_id::text, true);
    v_esperado := EXISTS (
      SELECT 1 FROM jsonb_array_elements_text(coalesce(r.cargos_lista, '[]'::jsonb)) c
      WHERE lower(btrim(c)) IN ('admin', 'engenheiro', 'gestor')
    );
    IF app.pode('nucleo.todos_locais') IS DISTINCT FROM v_esperado THEN
      RAISE EXCEPTION 'nucleo.todos_locais mudou para o perfil %: antes %, agora %',
        r.auth_user_id, v_esperado, app.pode('nucleo.todos_locais');
    END IF;
  END LOOP;
  PERFORM set_config('request.jwt.claim.sub', '', true);
  -- pontual:fim
END $$;
SELECT 'testes_0007 ok' AS resultado;
