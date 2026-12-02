-- =============================================================================
-- testes_0010.sql — conferência da 0010 (serviços comuns do núcleo), só leitura.
--   psql -1 -v ON_ERROR_STOP=1 -f banco/docs/testes_0010.sql
-- Só SELECT e RAISE. A gravação por perfil (numeração em sequência, auditoria
-- do antes/depois, notificação por cargo, marcar como lida, dia útil, Storage
-- de outra empresa e de módulo desligado) é provada no
-- scripts/testar-sql-local.sh, etapa 3d.
--
-- 1. Tabelas com empresa_id NOT NULL, RLS ligado, sem anon e sem DELETE.
-- 2. O app não grava direto em auditoria, notificacoes nem numeracoes.
-- 3. Funções: SECURITY DEFINER com search_path vazio; notificar exige
--    nucleo.notificacoes.enviar; dia_util roda com a RLS de quem chama.
-- 4. Auditoria ligada nos cadastros, no calendário e nos anexos.
-- 5. Bucket "anexos" privado, 10 MB, e as políticas do Storage.
-- 6. A matriz dos manifestos (bloco marcado) está em cargo_permissoes da
--    empresa 1 (pontual: a empresa pode tirar par depois).
-- 7. Perfil a perfil: só lê notificação dele (ou do cargo dele), auditoria
--    só com nucleo.auditoria.ver e tudo só da própria empresa.
-- =============================================================================

DO $$
DECLARE
  v_empresa uuid := '00000000-0000-0000-0000-000000000001';
  v_faltou text;
  v_def text;
  t text;
  f text;
  r record;
  v_n integer;
BEGIN
  FOREACH t IN ARRAY ARRAY['numeracoes', 'auditoria', 'anexos', 'notificacoes', 'notificacoes_lidas', 'feriados', 'turnos'] LOOP
    IF to_regclass(format('public.%I', t)) IS NULL THEN
      RAISE EXCEPTION 'falta a tabela public.%', t;
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = format('public.%I', t)::regclass) THEN
      RAISE EXCEPTION 'RLS desligado em public.%', t;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = t AND column_name = 'empresa_id' AND is_nullable = 'NO'
    ) THEN
      RAISE EXCEPTION 'public.%.empresa_id precisa ser NOT NULL', t;
    END IF;
    IF has_table_privilege('anon', format('public.%I', t), 'SELECT, INSERT, UPDATE, DELETE')
       OR has_table_privilege('authenticated', format('public.%I', t), 'DELETE, TRUNCATE, REFERENCES, TRIGGER') THEN
      RAISE EXCEPTION 'privilégio indevido em public.%', t;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = t) THEN
      RAISE EXCEPTION 'public.% sem política', t;
    END IF;
    IF EXISTS (
      SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = t
        AND position('empresa_atual' IN coalesce(qual, '') || coalesce(with_check, '')) = 0
    ) THEN
      RAISE EXCEPTION 'política de public.% sem filtro de empresa', t;
    END IF;
  END LOOP;
  IF has_table_privilege('authenticated', 'public.auditoria', 'INSERT, UPDATE')
     OR has_table_privilege('authenticated', 'public.notificacoes', 'INSERT, UPDATE')
     OR has_table_privilege('authenticated', 'public.numeracoes', 'INSERT, UPDATE') THEN
    RAISE EXCEPTION 'o app não pode gravar direto em auditoria, notificacoes ou numeracoes';
  END IF;

  FOREACH f IN ARRAY ARRAY['app.perfil_atual()', 'app.pode_anexo(text, text)', 'app.proximo_numero(uuid, text)', 'app.numerar()', 'app.auditar()',
                           'app.notificar(uuid, text, text, text, uuid, text, jsonb)',
                           'public.notificar(text, text, text, uuid, text, jsonb)'] LOOP
    v_def := pg_get_functiondef(f::regprocedure);
    IF position('SECURITY DEFINER' IN v_def) = 0 OR position('search_path TO ''''' IN v_def) = 0 THEN
      RAISE EXCEPTION '% precisa ser security definer com search_path vazio', f;
    END IF;
  END LOOP;
  IF position('app.exigir(''nucleo.notificacoes.enviar'')' IN pg_get_functiondef('public.notificar(text, text, text, uuid, text, jsonb)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'notificar precisa de app.exigir(nucleo.notificacoes.enviar)';
  END IF;
  IF (SELECT prosecdef FROM pg_proc WHERE oid = 'public.dia_util(date, uuid)'::regprocedure) THEN
    RAISE EXCEPTION 'dia_util precisa rodar com a RLS de quem chama (security invoker)';
  END IF;
  IF has_function_privilege('anon', 'public.notificar(text, text, text, uuid, text, jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.dia_util(date, uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.proximo_numero(uuid, text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.notificar(uuid, text, text, text, uuid, text, jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'app.perfil_atual()', 'EXECUTE')
     OR has_function_privilege('anon', 'app.pode_anexo(text, text)', 'EXECUTE')
     OR has_function_privilege('anon', 'app.numerar()', 'EXECUTE')
     OR has_function_privilege('anon', 'app.auditar()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.numerar()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.auditar()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.auditar_tabela(regclass)', 'EXECUTE')
     OR has_function_privilege('anon', 'app.auditar_tabela(regclass)', 'EXECUTE')
     OR has_function_privilege('anon', 'app.anexo_so_inativa()', 'EXECUTE') THEN
    RAISE EXCEPTION 'função do núcleo executável por quem não devia';
  END IF;

  FOREACH t IN ARRAY ARRAY['pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras', 'feriados', 'turnos', 'anexos'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_trigger
      WHERE tgname = 'auditoria' AND tgrelid = format('public.%I', t)::regclass AND NOT tgisinternal
    ) THEN
      RAISE EXCEPTION 'auditoria não está ligada em public.%', t;
    END IF;
  END LOOP;

  IF NOT EXISTS (
    SELECT 1 FROM storage.buckets
    WHERE id = 'anexos' AND public = false AND file_size_limit = 10485760
      AND allowed_mime_types @> ARRAY['application/pdf']::text[]
  ) THEN
    RAISE EXCEPTION 'bucket anexos precisa ser privado, com 10 MB e PDF/imagem';
  END IF;
  -- Anexo: empresa + app.pode_anexo (módulo ligado, nucleo.anexos.<acao> e
  -- <modulo>.ver), na tabela e no Storage, para ver e para enviar.
  FOR r IN SELECT * FROM (VALUES
    ('public', 'anexos', 'anexos_ver', 'ver'),
    ('public', 'anexos', 'anexos_inserir', 'enviar'),
    ('public', 'anexos', 'anexos_alterar', 'enviar'),
    ('storage', 'objects', 'plataforma_anexos_ver', 'ver'),
    ('storage', 'objects', 'plataforma_anexos_enviar', 'enviar')
  ) AS v(esquema, tabela, politica, acao) LOOP
    SELECT coalesce(qual, '') || ' ' || coalesce(with_check, '') INTO v_def
    FROM pg_policies WHERE schemaname = r.esquema AND tablename = r.tabela AND policyname = r.politica;
    IF v_def IS NULL OR position('empresa_atual' IN v_def) = 0
       OR position(format('pode_anexo(', r.acao) IN v_def) = 0
       OR position(format('''%s''', r.acao) IN v_def) = 0 THEN
      RAISE EXCEPTION 'política %.% precisa de empresa e app.pode_anexo(..., %)', r.tabela, r.politica, r.acao;
    END IF;
  END LOOP;
  v_def := pg_get_functiondef('app.pode_anexo(text, text)'::regprocedure);
  IF position('modulo_ativo' IN v_def) = 0 OR position('nucleo.anexos.' IN v_def) = 0
     OR position('|| ''.ver''' IN v_def) = 0 OR position('nucleo.cadastros.ver' IN v_def) = 0 THEN
    RAISE EXCEPTION 'app.pode_anexo precisa de módulo ligado, nucleo.anexos.<acao> e <modulo>.ver';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects'
             AND policyname LIKE 'plataforma_anexos%' AND cmd IN ('UPDATE', 'DELETE', 'ALL')) THEN
    RAISE EXCEPTION 'o app não troca nem apaga arquivo de anexo';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0010_servicos_nucleo.sql') THEN
    RAISE EXCEPTION '0010 não registrada em migracoes_aplicadas';
  END IF;

  -- pontual:inicio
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
  -- pontual:fim

  v_n := 0;
  FOR r IN
    SELECT p.id, p.auth_user_id, p.empresa_id FROM public.perfis_usuarios p
    WHERE coalesce(p.ativo, true) AND p.auth_user_id IS NOT NULL AND p.empresa_id IS NOT NULL
  LOOP
    v_n := v_n + 1;
    PERFORM set_config('request.jwt.claim.sub', r.auth_user_id::text, true);
    PERFORM set_config('role', 'authenticated', true);
    IF EXISTS (
      SELECT 1 FROM public.notificacoes n
      WHERE n.empresa_id <> r.empresa_id
         OR (n.para_perfil IS DISTINCT FROM r.id AND NOT coalesce(n.para_cargo = ANY (app.cargos()), false))
    ) THEN
      RAISE EXCEPTION 'perfil % leu notificação que não é dele', r.auth_user_id;
    END IF;
    IF EXISTS (SELECT 1 FROM public.notificacoes_lidas WHERE perfil_id <> r.id) THEN
      RAISE EXCEPTION 'perfil % leu marcação de leitura de outro', r.auth_user_id;
    END IF;
    IF NOT app.pode('nucleo.auditoria.ver') AND EXISTS (SELECT 1 FROM public.auditoria) THEN
      RAISE EXCEPTION 'perfil % leu auditoria sem nucleo.auditoria.ver', r.auth_user_id;
    END IF;
    IF EXISTS (SELECT 1 FROM public.anexos a WHERE NOT app.pode_anexo(a.modulo_id, 'ver')) THEN
      RAISE EXCEPTION 'perfil % leu anexo de módulo que não vê', r.auth_user_id;
    END IF;
    IF EXISTS (SELECT 1 FROM public.auditoria WHERE empresa_id <> r.empresa_id)
       OR EXISTS (SELECT 1 FROM public.anexos WHERE empresa_id <> r.empresa_id)
       OR EXISTS (SELECT 1 FROM public.feriados WHERE empresa_id <> r.empresa_id)
       OR EXISTS (SELECT 1 FROM public.turnos WHERE empresa_id <> r.empresa_id)
       OR EXISTS (SELECT 1 FROM public.numeracoes WHERE empresa_id <> r.empresa_id) THEN
      RAISE EXCEPTION 'perfil % leu dado de outra empresa', r.auth_user_id;
    END IF;
    PERFORM set_config('role', 'none', true);
  END LOOP;
  PERFORM set_config('request.jwt.claim.sub', '', true);
  IF v_n = 0 THEN
    RAISE NOTICE 'testes_0010: sem perfil com login; a leitura por perfil foi pulada';
  END IF;
END $$;
SELECT 'testes_0010 ok' AS resultado;
