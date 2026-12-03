-- =============================================================================
-- 0010_servicos_nucleo_reverter.sql — plataforma
-- Desfaz a 0010: saem as políticas do Storage e o bucket "anexos" (só se
-- estiver vazio), a auditoria ligada nos cadastros, as tabelas numeracoes,
-- auditoria, anexos, notificacoes, notificacoes_lidas, feriados e turnos COM
-- OS DADOS que tiverem, as funções novas e as permissões nucleo.auditoria.ver,
-- nucleo.anexos.* e nucleo.notificacoes.enviar. Idempotente.
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- ATENÇÃO: apaga histórico, avisos, feriados e turnos. Exporte antes se já
-- houver uso real. Com dados, só roda com a confirmação explícita, na mesma
-- transação e antes do resto: SET LOCAL app.reverter_apaga_dados = 'sim';
-- Arquivo enviado no Storage não é apagado aqui: com arquivo no bucket, a
-- reversão para (apague os arquivos pelo painel do Supabase antes).
-- =============================================================================
SET search_path = '';

DO $$
DECLARE
  v_dados boolean := false;
BEGIN
  IF to_regclass('public.auditoria') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS (SELECT 1 FROM public.auditoria) OR EXISTS (SELECT 1 FROM public.anexos)
             OR EXISTS (SELECT 1 FROM public.notificacoes) OR EXISTS (SELECT 1 FROM public.feriados)
             OR EXISTS (SELECT 1 FROM public.turnos) OR EXISTS (SELECT 1 FROM public.numeracoes)' INTO v_dados;
  END IF;
  IF v_dados AND coalesce(current_setting('app.reverter_apaga_dados', true), '') <> 'sim' THEN
    RAISE EXCEPTION 'Reverter a 0010 apagaria histórico, anexos, avisos e calendário. Exporte e confirme com app.reverter_apaga_dados = sim.';
  END IF;
  IF to_regclass('storage.objects') IS NOT NULL
     AND EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'anexos') THEN
    RAISE EXCEPTION 'O bucket anexos tem arquivos. Apague os arquivos pelo painel do Supabase antes de reverter a 0010.';
  END IF;
END $$;

DROP POLICY IF EXISTS plataforma_anexos_ver ON storage.objects;
DROP POLICY IF EXISTS plataforma_anexos_enviar ON storage.objects;
-- O Supabase só deixa apagar direto em storage.* com esta variável (o
-- bucket está vazio: o bloco acima já conferiu).
SET LOCAL storage.allow_delete_query = 'true';
DELETE FROM storage.buckets WHERE id = 'anexos';
RESET storage.allow_delete_query;

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras'] LOOP
    IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
      EXECUTE format('DROP TRIGGER IF EXISTS auditoria ON public.%I', t);
    END IF;
  END LOOP;
END $$;

DROP FUNCTION IF EXISTS public.notificar(text, text, text, uuid, text, jsonb);
DROP FUNCTION IF EXISTS public.dia_util(date, uuid);
DROP FUNCTION IF EXISTS app.notificar(uuid, text, text, text, uuid, text, jsonb);

DROP TABLE IF EXISTS public.notificacoes_lidas;
DROP TABLE IF EXISTS public.notificacoes;
DROP TABLE IF EXISTS public.anexos;
DROP TABLE IF EXISTS public.feriados;
DROP TABLE IF EXISTS public.turnos;
DROP TABLE IF EXISTS public.auditoria;
DROP TABLE IF EXISTS public.numeracoes;

DROP FUNCTION IF EXISTS app.anexo_so_inativa();
DROP FUNCTION IF EXISTS app.pode_anexo(text, text);
DROP FUNCTION IF EXISTS app.auditar_tabela(regclass);
DROP FUNCTION IF EXISTS app.auditar();
DROP FUNCTION IF EXISTS app.numerar();
DROP FUNCTION IF EXISTS app.proximo_numero(uuid, text);
DROP FUNCTION IF EXISTS app.perfil_atual();

DELETE FROM public.cargo_permissoes
WHERE permissao_id IN ('nucleo.auditoria.ver', 'nucleo.anexos.ver', 'nucleo.anexos.enviar', 'nucleo.notificacoes.enviar');
DELETE FROM public.permissoes
WHERE id IN ('nucleo.auditoria.ver', 'nucleo.anexos.ver', 'nucleo.anexos.enviar', 'nucleo.notificacoes.enviar');

DELETE FROM public.migracoes_aplicadas
WHERE escopo = 'plataforma' AND arquivo = '0010_servicos_nucleo.sql';
