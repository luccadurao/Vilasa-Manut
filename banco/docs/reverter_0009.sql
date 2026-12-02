-- Conferência da reversão da 0009. Só leitura (RAISE se divergir).
DO $$
BEGIN
  IF position('00000000-0000-0000-0000-000000000001' IN pg_get_functiondef('public.resolver_login(text, text)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'reversão da 0009: resolver_login não voltou ao texto da 0003';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0009_login_sem_codigo.sql') THEN
    RAISE EXCEPTION 'reversão da 0009: o registro em migracoes_aplicadas ficou';
  END IF;
  IF NOT has_function_privilege('anon', 'public.resolver_login(text, text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'reversão da 0009: anon perdeu resolver_login';
  END IF;
END $$;
