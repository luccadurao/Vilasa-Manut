-- =============================================================================
-- reverter_0010.sql — confere a reversão da 0010, só leitura.
-- =============================================================================
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['numeracoes', 'auditoria', 'anexos', 'notificacoes', 'notificacoes_lidas', 'feriados', 'turnos'] LOOP
    IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
      RAISE EXCEPTION 'public.% ficou depois da reversão', t;
    END IF;
  END LOOP;
  IF to_regprocedure('public.notificar(text, text, text, uuid, text, jsonb)') IS NOT NULL
     OR to_regprocedure('public.dia_util(date, uuid)') IS NOT NULL
     OR to_regprocedure('app.auditar()') IS NOT NULL
     OR to_regprocedure('app.proximo_numero(uuid, text)') IS NOT NULL
     OR to_regprocedure('app.perfil_atual()') IS NOT NULL
     OR to_regprocedure('app.pode_anexo(text, text)') IS NOT NULL THEN
    RAISE EXCEPTION 'função da 0010 ficou depois da reversão';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'auditoria' AND NOT tgisinternal) THEN
    RAISE EXCEPTION 'trigger de auditoria ficou depois da reversão';
  END IF;
  IF EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'anexos')
     OR EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND policyname LIKE 'plataforma_anexos%') THEN
    RAISE EXCEPTION 'bucket ou política de anexos ficou depois da reversão';
  END IF;
  IF EXISTS (SELECT 1 FROM public.permissoes WHERE id IN ('nucleo.auditoria.ver', 'nucleo.anexos.ver',
                                                          'nucleo.anexos.enviar', 'nucleo.notificacoes.enviar')) THEN
    RAISE EXCEPTION 'permissão da 0010 ficou depois da reversão';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0010_servicos_nucleo.sql') THEN
    RAISE EXCEPTION 'registro da 0010 ficou depois da reversão';
  END IF;
  IF to_regclass('public.pessoas') IS NULL THEN
    RAISE EXCEPTION 'a reversão da 0010 não pode tirar os cadastros da 0008';
  END IF;
END $$;
SELECT 'reverter_0010 ok' AS resultado;
