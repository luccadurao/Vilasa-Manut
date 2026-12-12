-- =============================================================================
-- testes_0012.sql — conferência da 0012 (versão e ciclo de vida dos módulos),
-- só leitura.
--   psql -1 -v ON_ERROR_STOP=1 -f banco/docs/testes_0012.sql
-- Só SELECT e RAISE. Ligar e desligar pelo operador, recusa ao admin da
-- empresa e assinatura adulterada são provados no scripts/testar-sql-local.sh,
-- etapa 3f.
--
-- 1. Funções: SECURITY DEFINER, search_path vazio; as RPCs da plataforma
--    exigem o operador e só o authenticated executa; as auxiliares são internas.
-- 2. meu_perfil traz versao_banco e operador_plataforma.
-- 3. O app não grava direto em empresa_modulos.
-- 4. migracoes_aplicadas: regra de escopo; 0000 a 0011 com a assinatura do
--    conteúdo (nenhuma ficou com o md5 do nome), 0000 e 0001 registradas.
-- =============================================================================

DO $$
DECLARE
  r record;
  v_def text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0012_ciclo_modulos.sql') THEN
    RAISE EXCEPTION 'a 0012 não está registrada em migracoes_aplicadas';
  END IF;

  -- 1. Funções.
  FOR r IN
    SELECT * FROM (VALUES
      ('app.eh_operador()'), ('app.exigir_operador()'),
      ('public.plataforma_definir_modulo(text, boolean, jsonb)'), ('public.plataforma_modulos()'),
      ('public.meu_perfil()')
    ) AS v(assinatura)
  LOOP
    IF NOT (SELECT prosecdef AND proconfig @> ARRAY['search_path=""']
            FROM pg_proc WHERE oid = r.assinatura::regprocedure) THEN
      RAISE EXCEPTION '% precisa de SECURITY DEFINER e search_path vazio', r.assinatura;
    END IF;
  END LOOP;
  FOR r IN
    SELECT * FROM (VALUES
      ('public.plataforma_definir_modulo(text, boolean, jsonb)'), ('public.plataforma_modulos()')
    ) AS v(assinatura)
  LOOP
    v_def := pg_get_functiondef(r.assinatura::regprocedure);
    IF position('app.exigir_operador()' IN v_def) = 0 THEN
      RAISE EXCEPTION '% não exige o operador', r.assinatura;
    END IF;
    IF has_function_privilege('anon', r.assinatura, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', r.assinatura, 'EXECUTE') THEN
      RAISE EXCEPTION '% tem grant fora do esperado', r.assinatura;
    END IF;
  END LOOP;
  IF has_function_privilege('authenticated', 'app.eh_operador()', 'EXECUTE')
     OR has_function_privilege('anon', 'app.eh_operador()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.exigir_operador()', 'EXECUTE')
     OR has_function_privilege('anon', 'app.exigir_operador()', 'EXECUTE') THEN
    RAISE EXCEPTION 'app.eh_operador e app.exigir_operador são internas: sem grant ao app';
  END IF;
  IF position('empresa_modulos_validar IMMEDIATE' IN
              pg_get_functiondef('public.plataforma_definir_modulo(text, boolean, jsonb)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'plataforma_definir_modulo precisa conferir a dependência na hora';
  END IF;

  -- 2. meu_perfil.
  v_def := pg_get_functiondef('public.meu_perfil()'::regprocedure);
  IF position('versao_banco' IN v_def) = 0 OR position('operador_plataforma' IN v_def) = 0 THEN
    RAISE EXCEPTION 'meu_perfil sem versao_banco ou operador_plataforma';
  END IF;
  IF has_function_privilege('anon', 'public.meu_perfil()', 'EXECUTE') THEN
    RAISE EXCEPTION 'meu_perfil não é do anon';
  END IF;

  -- 3. Sem gravação direta.
  IF has_table_privilege('authenticated', 'public.empresa_modulos', 'INSERT, UPDATE, DELETE, TRUNCATE')
     OR has_table_privilege('anon', 'public.empresa_modulos', 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE')
     OR has_table_privilege('authenticated', 'public.empresa_modulos_historico', 'INSERT, UPDATE, DELETE, TRUNCATE') THEN
    RAISE EXCEPTION 'o app não grava direto em empresa_modulos nem no histórico';
  END IF;

  -- 4. Migrações.
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'migracoes_aplicadas_modulo_chk'
                 AND conrelid = 'public.migracoes_aplicadas'::regclass) THEN
    RAISE EXCEPTION 'falta a regra de escopo em migracoes_aplicadas';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo < '0012' AND checksum IS NOT DISTINCT FROM md5(arquivo))
     OR EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo < '0012' AND (checksum IS NULL OR checksum !~ '^[0-9a-f]{32}$')) THEN
    RAISE EXCEPTION 'migração anterior à 0012 sem a assinatura do conteúdo';
  END IF;
  IF (SELECT count(*) FROM public.migracoes_aplicadas WHERE left(arquivo, 5) IN ('0000_', '0001_')) <> 2 THEN
    RAISE EXCEPTION 'a 0000 e a 0001 precisam estar registradas';
  END IF;
  IF (SELECT count(*) FROM public.migracoes_aplicadas WHERE arquivo < '0012') < 12 THEN
    RAISE EXCEPTION 'faltam migrações de 0000 a 0011 em migracoes_aplicadas';
  END IF;
END $$;
SELECT 'testes_0012 ok' AS resultado;
