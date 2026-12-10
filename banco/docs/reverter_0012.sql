-- =============================================================================
-- reverter_0012.sql — confere a reversão da 0012, só leitura.
-- =============================================================================
DO $$
BEGIN
  IF to_regprocedure('public.plataforma_definir_modulo(text, boolean, jsonb)') IS NOT NULL
     OR to_regprocedure('public.plataforma_modulos()') IS NOT NULL
     OR to_regprocedure('app.eh_operador()') IS NOT NULL
     OR to_regprocedure('app.exigir_operador()') IS NOT NULL THEN
    RAISE EXCEPTION 'a reversão deixou função da 0012';
  END IF;
  IF position('versao_banco' IN pg_get_functiondef('public.meu_perfil()'::regprocedure)) > 0
     OR position('operador_plataforma' IN pg_get_functiondef('public.meu_perfil()'::regprocedure)) > 0 THEN
    RAISE EXCEPTION 'meu_perfil não voltou ao texto da 0008';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'migracoes_aplicadas_modulo_chk') THEN
    RAISE EXCEPTION 'a regra de escopo ficou';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0012_ciclo_modulos.sql'
                                                       OR aplicado_por = 'registro retroativo') THEN
    RAISE EXCEPTION 'o registro da 0012 ou o retroativo da 0000/0001 ficou';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE escopo = 'plataforma' AND arquivo < '0012'
             AND checksum IS DISTINCT FROM md5(arquivo)) THEN
    RAISE EXCEPTION 'as assinaturas antigas não voltaram';
  END IF;
END $$;
SELECT 'reverter_0012 ok' AS resultado;
