-- =============================================================================
-- testes_0009.sql — conferência da 0009 (login sem código de empresa), só leitura.
--   psql -1 -v ON_ERROR_STOP=1 -f banco/docs/testes_0009.sql
-- O login de verdade (sem código, com nome repetido entre empresas) é provado
-- no scripts/testar-sql-local.sh, etapa 3c.
-- =============================================================================
DO $$
DECLARE
  v_def text := pg_get_functiondef('public.resolver_login(text, text)'::regprocedure);
BEGIN
  IF position('00000000-0000-0000-0000-000000000001' IN v_def) > 0 THEN
    RAISE EXCEPTION 'resolver_login ainda cai fixo na empresa 1';
  END IF;
  IF position('SECURITY DEFINER' IN v_def) = 0 OR position('search_path TO ''''' IN v_def) = 0 THEN
    RAISE EXCEPTION 'resolver_login precisa ser security definer com search_path vazio';
  END IF;
  IF NOT has_function_privilege('anon', 'public.resolver_login(text, text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon precisa chamar resolver_login (é o login)';
  END IF;
  IF public.resolver_login('', NULL) IS NOT NULL OR public.resolver_login(repeat('x', 81), NULL) IS NOT NULL THEN
    RAISE EXCEPTION 'resolver_login aceitou texto vazio ou longo demais';
  END IF;
  IF public.resolver_login('qualquer', 'EMPRESA-QUE-NAO-EXISTE') IS NOT NULL THEN
    RAISE EXCEPTION 'resolver_login aceitou empresa inexistente';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0009_login_sem_codigo.sql') THEN
    RAISE EXCEPTION '0009 não registrada em migracoes_aplicadas';
  END IF;
END $$;
SELECT 'testes_0009 ok' AS resultado;
