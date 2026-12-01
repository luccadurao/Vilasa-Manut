-- =============================================================================
-- testes_0008.sql — conferência da 0008 (base comum do núcleo), só leitura.
--   psql -1 -v ON_ERROR_STOP=1 -f banco/docs/testes_0008.sql
-- Só SELECT e RAISE. A gravação por perfil (outra empresa, sem permissão,
-- sem DELETE) é provada no scripts/testar-sql-local.sh, etapa 3b.
--
-- 1. empresas com fuso, moeda e locale preenchidos.
-- 2. Cada cadastro: empresa_id NOT NULL com default, RLS ligado, políticas
--    por empresa + nucleo.cadastros.ver/editar, sem DELETE e sem anon.
-- 3. meu_perfil devolve fuso, moeda, locale e pessoa_id.
-- 4. A matriz dos manifestos (bloco marcado) está em cargo_permissoes da
--    empresa 1 (pontual: a empresa pode tirar par depois).
-- 5. Perfil a perfil: quem não tem nucleo.cadastros.ver não lê linha nenhuma,
--    e quem tem só lê a própria empresa.
-- =============================================================================

DO $$
DECLARE
  v_empresa uuid := '00000000-0000-0000-0000-000000000001';
  v_faltou text;
  v_def text;
  t text;
  r record;
  v_n integer;
BEGIN
  IF EXISTS (SELECT 1 FROM public.empresas WHERE fuso IS NULL OR moeda IS NULL OR locale IS NULL) THEN
    RAISE EXCEPTION 'empresa sem fuso, moeda ou locale';
  END IF;

  FOREACH t IN ARRAY ARRAY['pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras'] LOOP
    IF to_regclass(format('public.%I', t)) IS NULL THEN
      RAISE EXCEPTION 'falta a tabela public.%', t;
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = format('public.%I', t)::regclass) THEN
      RAISE EXCEPTION 'RLS desligado em public.%', t;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = t AND column_name = 'empresa_id'
        AND is_nullable = 'NO' AND column_default LIKE '%empresa_atual%'
    ) THEN
      RAISE EXCEPTION 'public.%.empresa_id precisa ser NOT NULL com default app.empresa_atual()', t;
    END IF;
    IF has_table_privilege('anon', format('public.%I', t), 'SELECT, INSERT, UPDATE, DELETE')
       OR has_table_privilege('authenticated', format('public.%I', t), 'DELETE, TRUNCATE, REFERENCES, TRIGGER') THEN
      RAISE EXCEPTION 'privilégio indevido em public.%', t;
    END IF;
    SELECT string_agg(coalesce(qual, '') || ' ' || coalesce(with_check, ''), ' ') INTO v_def
    FROM pg_policies WHERE schemaname = 'public' AND tablename = t;
    IF v_def IS NULL OR position('empresa_atual' IN v_def) = 0
       OR position('nucleo.cadastros.ver' IN v_def) = 0
       OR position('nucleo.cadastros.editar' IN v_def) = 0 THEN
      RAISE EXCEPTION 'políticas de public.% precisam de empresa_atual, cadastros.ver e cadastros.editar', t;
    END IF;
  END LOOP;

  -- Ligações só dentro da mesma empresa (FK composta).
  IF (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'perfis_usuarios_pessoa_fkey')
       IS DISTINCT FROM 'FOREIGN KEY (empresa_id, pessoa_id) REFERENCES pessoas(empresa_id, id)'
     AND (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'perfis_usuarios_pessoa_fkey')
       IS DISTINCT FROM 'FOREIGN KEY (empresa_id, pessoa_id) REFERENCES public.pessoas(empresa_id, id)' THEN
    RAISE EXCEPTION 'perfis_usuarios.pessoa_id precisa de FK (empresa_id, pessoa_id)';
  END IF;
  IF position('(empresa_id, pai_id)' IN coalesce((SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'centros_custo_pai_fkey'), '')) = 0 THEN
    RAISE EXCEPTION 'centros_custo.pai_id precisa de FK (empresa_id, pai_id)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pessoas_matricula_key')
     OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'parceiros_documento_key') THEN
    RAISE EXCEPTION 'matrícula e documento do parceiro precisam ser únicos por empresa';
  END IF;

  v_def := pg_get_functiondef('public.meu_perfil()'::regprocedure);
  IF position('''locale''' IN v_def) = 0 OR position('''moeda''' IN v_def) = 0
     OR position('''fuso''' IN v_def) = 0 OR position('pessoa_id' IN v_def) = 0 THEN
    RAISE EXCEPTION 'meu_perfil não devolve fuso, moeda, locale e pessoa_id';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0008_base_comum.sql') THEN
    RAISE EXCEPTION '0008 não registrada em migracoes_aplicadas';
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
    ('admin', 'nucleo.cadastros.editar'),
    ('admin', 'nucleo.cadastros.ver'),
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
    ('engenheiro', 'nucleo.cadastros.ver'),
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
    ('gestor', 'nucleo.cadastros.ver'),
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
    ('pcm', 'nucleo.cadastros.ver'),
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
  IF (SELECT count(*) FROM public.unidades_medida WHERE empresa_id = v_empresa) < 6 THEN
    RAISE EXCEPTION 'unidades comuns não vieram para a empresa 1';
  END IF;
  -- pontual:fim

  v_n := 0;
  FOR r IN
    SELECT p.auth_user_id, p.empresa_id FROM public.perfis_usuarios p
    WHERE coalesce(p.ativo, true) AND p.auth_user_id IS NOT NULL AND p.empresa_id IS NOT NULL
  LOOP
    v_n := v_n + 1;
    PERFORM set_config('request.jwt.claim.sub', r.auth_user_id::text, true);
    PERFORM set_config('role', 'authenticated', true);
    IF NOT app.pode('nucleo.cadastros.ver') AND EXISTS (SELECT 1 FROM public.unidades_medida) THEN
      RAISE EXCEPTION 'perfil % leu cadastros sem nucleo.cadastros.ver', r.auth_user_id;
    END IF;
    IF EXISTS (SELECT 1 FROM public.unidades_medida WHERE empresa_id <> r.empresa_id)
       OR EXISTS (SELECT 1 FROM public.pessoas WHERE empresa_id <> r.empresa_id) THEN
      RAISE EXCEPTION 'perfil % leu cadastro de outra empresa', r.auth_user_id;
    END IF;
    PERFORM set_config('role', 'none', true);
  END LOOP;
  PERFORM set_config('request.jwt.claim.sub', '', true);
  IF v_n = 0 THEN
    RAISE NOTICE 'testes_0008: sem perfil com login; a leitura por perfil foi pulada';
  END IF;
END $$;
SELECT 'testes_0008 ok' AS resultado;
