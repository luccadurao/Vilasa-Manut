-- =============================================================================
-- 0012_ciclo_modulos.sql — plataforma
-- Fase 6 do núcleo: versão de cada módulo e ciclo de vida (ligar/desligar).
-- Pré-requisito: 0000 a 0011.
-- Idempotente. Uma transação:
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Reversão: banco/migracoes/reverter/0012_ciclo_modulos_reverter.sql
--
-- O que faz:
--   1. app.eh_operador() e app.exigir_operador(): o operador da plataforma é
--      quem vende e administra o sistema (plataforma_usuarios), nunca uma
--      pessoa do cliente. Internas, sem grant ao app.
--   2. meu_perfil (texto da 0008 + campos): cada módulo ligado traz a
--      versao_banco (modulos.versao_atual, gravada pelo bloco de catálogo da
--      migração que instalou aquela versão), e o perfil traz
--      operador_plataforma. O front não carrega módulo do app mais novo que
--      o banco (nucleo/resolver.js).
--   3. plataforma_definir_modulo(modulo, ativo, config) liga, desliga e
--      ajusta a config de um módulo na empresa da sessão; plataforma_modulos()
--      lista o catálogo, o estado na empresa e o histórico. Só o operador.
--      Dependência e módulo obrigatório continuam conferidos pelo gatilho da
--      0002/0003, agora na hora (não só no commit); o histórico continua
--      gravado pelo gatilho de empresa_modulos.
--   4. migracoes_aplicadas: escopo 'modulo' exige modulo_id (migração própria
--      de módulo); 'plataforma' não tem modulo_id.
--   5. Assinaturas: o bloco <<checksums>> grava o md5 do conteúdo de cada
--      migração anterior (no lugar do md5 do nome), registra a 0000 e a 0001
--      e para se uma migração mudou depois de aplicada. Toda migração nova
--      traz o bloco (o validador confere). O registro desta migração ainda
--      guarda o md5 do nome: a próxima acerta.
--
-- Exceções à regra do exigir (CLAUDE.md, regra 4), de propósito:
--   - plataforma_definir_modulo e plataforma_modulos chamam
--     app.exigir_operador(), não app.exigir: ligar módulo é decisão de
--     contrato, não permissão de cargo da empresa;
--   - app.eh_operador é auxiliar que só responde sim/não.
-- =============================================================================
SET search_path = '';

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0011_isolamento.sql')
     OR to_regprocedure('app.modulo_ativo_na(uuid, text)') IS NULL THEN
    RAISE EXCEPTION 'Esquema inesperado: aplique a 0000 a 0011 antes da 0012';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 0. Assinaturas das migrações anteriores (antes de qualquer mudança: se o
--    banco divergir do repositório, a migração para sem criar nada).
-- ---------------------------------------------------------------------------
-- <<checksums>>
-- Gerado por scripts/gerar-catalogo-sql.js --checksums. Não edite à mão.
-- Assinatura (md5 do conteúdo) de cada migração anterior a esta.
DO $checksums$
DECLARE
  r record;
  v_atual text;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('0000_base_producao_2026-11-24.sql', '7275b3221553b92529b6cab2843a6105'),
    ('0001_seguranca_minima.sql', '325e53f8464d149c3308ad0b6792bec3'),
    ('0002_plataforma_empresas_modulos.sql', 'f09ed61f908783f73874e9ead5361559'),
    ('0003_empresa_id_em_tudo.sql', 'baf7b777a7c1a69f10ab72641d3bb112'),
    ('0004_locais_ativos.sql', '830df5ef5ab8c76d98032c07bda94325'),
    ('0005_offline_qr.sql', 'e5304d06e73ac750445a3ca2ca70c66f'),
    ('0006_nome_neutro.sql', '7143ff901f7dfc4a8ac178c6b308d99b'),
    ('0007_permissoes_sem_cargo.sql', '2dd543eb8747c9c4c3bc8642ff4e408f'),
    ('0008_base_comum.sql', 'af2e0d2857992a8f2c536820c9c0a012'),
    ('0009_login_sem_codigo.sql', '8d26c7fb69073715bd80130533c92e34'),
    ('0010_servicos_nucleo.sql', 'fe19b00c5fe9175db7f4507fcc603ffd'),
    ('0011_isolamento.sql', 'b9f208e1f628bfdeba63ce3feae92073')
  ) AS v(arquivo, md5) LOOP
    SELECT ma.checksum INTO v_atual FROM public.migracoes_aplicadas ma WHERE ma.arquivo = r.arquivo LIMIT 1;
    IF NOT FOUND THEN
      IF left(r.arquivo, 5) IN ('0000_', '0001_') THEN
        INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)
        VALUES ('plataforma', NULL, r.arquivo, r.md5, 'registro retroativo')
        ON CONFLICT (escopo, arquivo) DO NOTHING;
      ELSE
        RAISE EXCEPTION 'A migração % não está registrada em migracoes_aplicadas: aplique as migrações em ordem.', r.arquivo;
      END IF;
    ELSIF v_atual IS NULL OR v_atual = md5(r.arquivo) THEN
      UPDATE public.migracoes_aplicadas SET checksum = r.md5 WHERE arquivo = r.arquivo;
    ELSIF v_atual <> r.md5 THEN
      RAISE EXCEPTION 'A migração % mudou depois de aplicada (assinatura no banco %, no arquivo %). Correção é migração nova, nunca editar a aplicada.',
        r.arquivo, v_atual, r.md5;
    END IF;
  END LOOP;
END
$checksums$;
-- <<fim-checksums>>

-- ---------------------------------------------------------------------------
-- 1. Operador da plataforma.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.eh_operador()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT auth.uid() IS NOT NULL
     AND EXISTS (SELECT 1 FROM public.plataforma_usuarios pu WHERE pu.auth_user_id = auth.uid())
$function$;
REVOKE ALL ON FUNCTION app.eh_operador() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app.exigir_operador()
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NOT app.eh_operador() THEN
    RAISE EXCEPTION 'VM403: só o operador da plataforma liga, desliga e vê o ciclo dos módulos.'
      USING ERRCODE = 'VM403';
  END IF;
END
$function$;
REVOKE ALL ON FUNCTION app.exigir_operador() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. meu_perfil: versão do banco por módulo e operador_plataforma.
--    Texto da 0008 + versao_banco em cada módulo + operador_plataforma.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.meu_perfil()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT to_jsonb(x) FROM (
    SELECT
      p.id,
      p.matricula,
      p.nome,
      p.cargos_lista,
      (
        SELECT coalesce(jsonb_object_agg(c.codigo, c.nome), '{}'::jsonb)
        FROM public.cargos c
        WHERE c.empresa_id = p.empresa_id
          AND c.codigo IN (
            SELECT lower(btrim(x))
            FROM jsonb_array_elements_text(coalesce(p.cargos_lista, '[]'::jsonb)) x
          )
      ) AS cargos_nomes,
      p.obras_permitidas AS locais_permitidos,
      p.obras_permitidas,
      p.ativo,
      p.empresa_id,
      p.pessoa_id,
      app.versao_minima_app(p.empresa_id) AS versao_minima_app,
      app.eh_operador() AS operador_plataforma,
      (
        SELECT jsonb_build_object(
          'id', e.id, 'codigo', e.codigo, 'nome', e.nome, 'marca', e.marca, 'termos', e.termos,
          'fuso', e.fuso, 'moeda', e.moeda, 'locale', e.locale
        )
        FROM public.empresas e
        WHERE e.id = p.empresa_id
      ) AS empresa,
      (
        SELECT coalesce(jsonb_agg(jsonb_build_object(
          'id', em.modulo_id, 'versao_config', em.config_versao, 'config', em.config,
          'versao_banco', m.versao_atual
        ) ORDER BY em.modulo_id), '[]'::jsonb)
        FROM public.empresa_modulos em
        JOIN public.modulos m ON m.id = em.modulo_id
        WHERE em.empresa_id = p.empresa_id
          AND em.ativo
          AND (em.inicio IS NULL OR em.inicio <= CURRENT_DATE)
          AND (em.valido_ate IS NULL OR em.valido_ate >= CURRENT_DATE)
      ) AS modulos,
      (
        SELECT coalesce(jsonb_agg(perm.id ORDER BY perm.id), '[]'::jsonb)
        FROM public.permissoes perm
        WHERE app.pode(perm.id)
      ) AS permissoes
    FROM public.perfis_usuarios p
    WHERE p.auth_user_id = auth.uid()
    LIMIT 1
  ) x
$function$;
-- meu_perfil é exceção do portal (CLAUDE.md, regra 4).
REVOKE ALL ON FUNCTION public.meu_perfil() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meu_perfil() TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. Ciclo de vida: ligar, desligar e ajustar a config (só o operador).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.plataforma_definir_modulo(
  p_modulo text,
  p_ativo boolean,
  p_config jsonb DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_empresa uuid;
  v_linha public.empresa_modulos%rowtype;
  v_ruim text;
BEGIN
  PERFORM app.exigir_operador();
  v_empresa := app.empresa_atual();
  IF v_empresa IS NULL THEN
    RAISE EXCEPTION 'SEM_EMPRESA: o operador precisa de um perfil ativo na empresa.' USING ERRCODE = 'P0001';
  END IF;
  IF p_modulo IS NULL OR NOT EXISTS (SELECT 1 FROM public.modulos m WHERE m.id = p_modulo) THEN
    RAISE EXCEPTION 'MODULO_DESCONHECIDO: o módulo "%" não está no catálogo.', p_modulo USING ERRCODE = 'P0001';
  END IF;
  IF p_ativo IS NULL THEN
    RAISE EXCEPTION 'ATIVO_OBRIGATORIO: diga se o módulo fica ligado ou desligado.' USING ERRCODE = 'P0001';
  END IF;
  IF p_config IS NOT NULL THEN
    IF jsonb_typeof(p_config) <> 'object' OR length(p_config::text) > 4000 THEN
      RAISE EXCEPTION 'CONFIG_INVALIDA: a config é um objeto simples (até 4000 caracteres).' USING ERRCODE = 'P0001';
    END IF;
    SELECT string_agg(k.key, ', ') INTO v_ruim
    FROM jsonb_each(p_config) k
    WHERE k.key !~ '^[a-z][a-z0-9_]{0,59}$'
       OR jsonb_typeof(k.value) NOT IN ('string', 'number', 'boolean', 'null');
    IF v_ruim IS NOT NULL THEN
      RAISE EXCEPTION 'CONFIG_INVALIDA: chave ou valor não aceito: %.', v_ruim USING ERRCODE = 'P0001';
    END IF;
  END IF;

  INSERT INTO public.empresa_modulos AS em (empresa_id, modulo_id, ativo, origem, config, atualizado_por)
  VALUES (v_empresa, p_modulo, p_ativo, 'avulso', coalesce(p_config, '{}'::jsonb), auth.uid())
  ON CONFLICT (empresa_id, modulo_id) DO UPDATE SET
    ativo = EXCLUDED.ativo,
    config = CASE WHEN p_config IS NULL THEN em.config ELSE em.config || p_config END,
    config_versao = CASE WHEN p_config IS NULL OR em.config || p_config = em.config
                         THEN em.config_versao ELSE em.config_versao + 1 END,
    atualizado_por = auth.uid()
  RETURNING * INTO v_linha;

  -- Dependência e módulo obrigatório: o gatilho é adiado para o commit; aqui
  -- ele roda já, para o erro voltar nesta chamada.
  SET CONSTRAINTS public.empresa_modulos_validar IMMEDIATE;
  -- Volta ao modo adiado para o resto da transação de quem chamou.
  SET CONSTRAINTS public.empresa_modulos_validar DEFERRED;

  RETURN jsonb_build_object(
    'modulo', v_linha.modulo_id, 'ativo', v_linha.ativo, 'config', v_linha.config,
    'versao_config', v_linha.config_versao, 'atualizado_em', v_linha.atualizado_em
  );
END
$function$;
REVOKE ALL ON FUNCTION public.plataforma_definir_modulo(text, boolean, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.plataforma_definir_modulo(text, boolean, jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.plataforma_modulos()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_empresa uuid;
BEGIN
  PERFORM app.exigir_operador();
  v_empresa := app.empresa_atual();
  IF v_empresa IS NULL THEN
    RAISE EXCEPTION 'SEM_EMPRESA: o operador precisa de um perfil ativo na empresa.' USING ERRCODE = 'P0001';
  END IF;
  RETURN jsonb_build_object(
    'modulos', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', m.id, 'nome', m.nome, 'categoria', m.categoria, 'obrigatorio', m.obrigatorio,
        'depende', to_jsonb(coalesce(m.depende, ARRAY[]::text[])), 'versao_banco', m.versao_atual,
        'estagio', m.estagio,
        'ativo', coalesce(em.ativo, false), 'inicio', em.inicio, 'valido_ate', em.valido_ate,
        'config', coalesce(em.config, '{}'::jsonb), 'versao_config', em.config_versao,
        'atualizado_em', em.atualizado_em
      ) ORDER BY m.id), '[]'::jsonb)
      FROM public.modulos m
      LEFT JOIN public.empresa_modulos em ON em.modulo_id = m.id AND em.empresa_id = v_empresa
    ),
    'historico', (
      SELECT coalesce(jsonb_agg(h.item ORDER BY h.em DESC), '[]'::jsonb)
      FROM (
        SELECT hi.em, jsonb_build_object(
          'modulo', hi.modulo_id, 'operacao', hi.operacao,
          'ativo_antes', hi.antes -> 'ativo', 'ativo_depois', hi.depois -> 'ativo',
          'config_mudou', (hi.antes -> 'config') IS DISTINCT FROM (hi.depois -> 'config'),
          'por', coalesce(
            (SELECT pu.nome FROM public.perfis_usuarios pu WHERE pu.auth_user_id = hi.por LIMIT 1),
            CASE WHEN hi.por IS NULL THEN 'migração' ELSE 'operador' END),
          'em', hi.em
        ) AS item
        FROM public.empresa_modulos_historico hi
        WHERE hi.empresa_id = v_empresa
        ORDER BY hi.em DESC
        LIMIT 30
      ) h
    )
  );
END
$function$;
REVOKE ALL ON FUNCTION public.plataforma_modulos() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.plataforma_modulos() TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Escopo de migração: 'modulo' exige modulo_id; 'plataforma' não tem.
-- ---------------------------------------------------------------------------
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'migracoes_aplicadas_modulo_chk'
                 AND conrelid = 'public.migracoes_aplicadas'::regclass) THEN
    ALTER TABLE public.migracoes_aplicadas ADD CONSTRAINT migracoes_aplicadas_modulo_chk
      CHECK ((escopo = 'modulo') = (modulo_id IS NOT NULL));
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Registro e conferência final.
-- ---------------------------------------------------------------------------
INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)
VALUES ('plataforma', NULL, '0012_ciclo_modulos.sql', md5('0012_ciclo_modulos.sql'), current_user)
ON CONFLICT (escopo, arquivo) DO NOTHING;

DO $$
BEGIN
  IF has_function_privilege('anon', 'public.plataforma_definir_modulo(text, boolean, jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.plataforma_modulos()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.eh_operador()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.exigir_operador()', 'EXECUTE') THEN
    RAISE EXCEPTION 'grants da 0012 fora do esperado';
  END IF;
  IF has_table_privilege('authenticated', 'public.empresa_modulos', 'INSERT, UPDATE, DELETE') THEN
    RAISE EXCEPTION 'o app não grava direto em empresa_modulos: só pela plataforma_definir_modulo';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE checksum = md5(arquivo) AND arquivo < '0012') THEN
    RAISE EXCEPTION 'ficou migração anterior sem a assinatura do conteúdo';
  END IF;
END $$;
