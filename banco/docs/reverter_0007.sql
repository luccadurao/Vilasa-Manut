-- Conferência da reversão da 0007. Só leitura (RAISE se divergir).
-- Roda logo depois de reverter/0007_permissoes_sem_cargo_reverter.sql (scripts/testar-sql-local.sh).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'cargos' AND column_name = 'todas_permissoes') THEN
    RAISE EXCEPTION 'reversão da 0007: a coluna cargos.todas_permissoes ficou';
  END IF;
  IF position('''admin''' IN pg_get_functiondef('app.avaliar_permissao(text, text[])'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'reversão da 0007: app.avaliar_permissao não voltou ao texto da 0002';
  END IF;
  IF position('''engenheiro''' IN pg_get_functiondef('app.local_ok(uuid)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'reversão da 0007: app.local_ok não voltou ao texto da 0004';
  END IF;
  IF position('cargos_nomes' IN pg_get_functiondef('public.meu_perfil()'::regprocedure)) > 0
     OR position('locais_permitidos' IN pg_get_functiondef('public.meu_perfil()'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'reversão da 0007: meu_perfil precisava voltar ao texto da 0006';
  END IF;
  IF position('financeiro' IN (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'modulos_categoria_chk')) > 0 THEN
    RAISE EXCEPTION 'reversão da 0007: a categoria financeiro ficou';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0007_permissoes_sem_cargo.sql') THEN
    RAISE EXCEPTION 'reversão da 0007: o registro em migracoes_aplicadas ficou';
  END IF;
  IF has_function_privilege('anon', 'public.meu_perfil()', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.meu_perfil()', 'EXECUTE') THEN
    RAISE EXCEPTION 'reversão da 0007: privilégios de meu_perfil mudaram';
  END IF;
END $$;
