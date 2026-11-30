-- =============================================================================
-- 0007_permissoes_sem_cargo.sql — plataforma
-- Fase 4 do núcleo: nenhuma permissão depende do NOME do cargo.
-- Pré-requisito: 0000 a 0006. Idempotente. Uma transação:
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Reversão: banco/migracoes/reverter/0007_permissoes_sem_cargo_reverter.sql
--
-- O que faz:
--   1. cargos.todas_permissoes: o cargo marcado recebe toda permissão de módulo
--      ativo. Na primeira aplicação, o cargo admin de cada empresa é marcado
--      (e criado onde faltar). Depois, é dado: quem decide é o cadastro.
--   2. app.avaliar_permissao deixa de tratar 'admin' como especial: vale
--      todas_permissoes ou o par em cargo_permissoes (sempre com o módulo ativo).
--   3. app.local_ok deixa de listar admin, engenheiro e gestor: ver todos os
--      locais é a permissão nucleo.todos_locais (no catálogo abaixo, dada a
--      esses três cargos, que é o acesso de hoje).
--   4. modulos.categoria aceita também comercial e financeiro.
--   5. meu_perfil devolve também cargos_nomes (código -> nome do cargo).
--   6. Catálogo (modulos, permissoes, cargo_permissoes padrão) gerado pelos
--      manifestos: scripts/gerar-catalogo-sql.js.
--
-- O que NÃO faz, de propósito (fase 5):
--   - não troca app.tem_cargo das políticas e RPCs antigas da 0000;
--   - não tira par de cargo_permissoes que a empresa já tenha.
-- =============================================================================
SET search_path = '';

DO $$ BEGIN
  IF to_regprocedure('app.avaliar_permissao(text, text[])') IS NULL
     OR to_regprocedure('app.local_ok(uuid)') IS NULL
     OR to_regprocedure('public.meu_perfil()') IS NULL
     OR to_regclass('public.cargos') IS NULL
     OR NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0006_nome_neutro.sql') THEN
    RAISE EXCEPTION 'Esquema inesperado: aplique a 0000 a 0006 antes da 0007';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 1. Cargo com todas as permissões. A marcação inicial roda só na primeira
--    aplicação (antes do registro em migracoes_aplicadas): reaplicar não
--    desfaz o que a empresa mudou depois.
-- ---------------------------------------------------------------------------
ALTER TABLE public.cargos ADD COLUMN IF NOT EXISTS todas_permissoes boolean NOT NULL DEFAULT false;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0007_permissoes_sem_cargo.sql') THEN
    INSERT INTO public.cargos (empresa_id, codigo, nome, sistema, todas_permissoes)
    SELECT e.id, 'admin', 'Administrador Master', true, true
    FROM public.empresas e
    ON CONFLICT (empresa_id, codigo) DO NOTHING;

    UPDATE public.cargos SET todas_permissoes = true WHERE codigo = 'admin';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 2. app.pode sem nome de cargo.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.avaliar_permissao(p_permissao text, p_cargos text[])
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  WITH cargos AS (
    SELECT coalesce(array_agg(lower(btrim(c))), ARRAY[]::text[]) AS lista
    FROM unnest(coalesce(p_cargos, ARRAY[]::text[])) AS c
    WHERE btrim(coalesce(c, '')) <> ''
  )
  SELECT EXISTS (
    SELECT 1
    FROM public.permissoes perm
    CROSS JOIN cargos
    WHERE perm.id = p_permissao
      AND app.modulo_ativo(perm.modulo_id)
      AND (
        EXISTS (
          SELECT 1
          FROM public.cargos cg
          WHERE cg.empresa_id = app.empresa_atual()
            AND cg.codigo = ANY (cargos.lista)
            AND cg.todas_permissoes
            AND coalesce(cg.ativo, true)
        )
        OR EXISTS (
          SELECT 1
          FROM public.cargo_permissoes cp
          WHERE cp.empresa_id = app.empresa_atual()
            AND cp.permissao_id = perm.id
            AND cp.cargo_codigo = ANY (cargos.lista)
        )
      )
  )
$function$;

REVOKE ALL ON FUNCTION app.avaliar_permissao(text, text[]) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. app.local_ok (texto da 0004 sem a lista de cargos).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.local_ok(p_local uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.perfis_usuarios u
    WHERE u.auth_user_id = auth.uid()
      AND coalesce(u.ativo, true)
      AND (
        p_local IS NULL
        OR (
          (
            NOT EXISTS (SELECT 1 FROM public.locais l WHERE l.id = p_local)
            OR EXISTS (
              SELECT 1 FROM public.locais l
              WHERE l.id = p_local AND l.empresa_id = u.empresa_id
            )
          )
          AND (
            app.pode('nucleo.todos_locais')
            OR EXISTS (
              SELECT 1
              FROM jsonb_array_elements_text(
                CASE
                  WHEN u.obras_permitidas IS NULL OR u.obras_permitidas = '[]'::jsonb
                  THEN '["TODAS"]'::jsonb
                  ELSE u.obras_permitidas
                END
              ) o
              WHERE o = 'TODAS'
                 OR o = p_local::text
                 OR o = (
                   SELECT l.codigo
                   FROM public.locais l
                   WHERE l.id = p_local AND l.empresa_id = u.empresa_id
                 )
                 OR EXISTS (
                   SELECT 1
                   FROM public.locais alvo
                   JOIN public.locais lib
                     ON lib.empresa_id = alvo.empresa_id
                    AND alvo.caminho LIKE lib.caminho || '%'
                   WHERE alvo.id = p_local
                     AND alvo.empresa_id = u.empresa_id
                     AND (o = lib.id::text OR o = lib.codigo)
                 )
            )
          )
        )
      )
  )
$function$;

REVOKE ALL ON FUNCTION app.local_ok(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION app.local_ok(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Categorias de módulo para vendas, compras, RH e financeiro.
-- ---------------------------------------------------------------------------
ALTER TABLE public.modulos DROP CONSTRAINT IF EXISTS modulos_categoria_chk;
ALTER TABLE public.modulos ADD CONSTRAINT modulos_categoria_chk
  CHECK (categoria IN ('manutencao', 'producao', 'suprimentos', 'pessoas', 'plataforma', 'comercial', 'financeiro'));

-- ---------------------------------------------------------------------------
-- 5. meu_perfil com cargos_nomes (texto da 0006 + um campo).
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
      app.versao_minima_app(p.empresa_id) AS versao_minima_app,
      (
        SELECT jsonb_build_object(
          'id', e.id, 'codigo', e.codigo, 'nome', e.nome, 'marca', e.marca, 'termos', e.termos
        )
        FROM public.empresas e
        WHERE e.id = p.empresa_id
      ) AS empresa,
      (
        SELECT coalesce(jsonb_agg(jsonb_build_object(
          'id', em.modulo_id, 'versao_config', em.config_versao, 'config', em.config
        ) ORDER BY em.modulo_id), '[]'::jsonb)
        FROM public.empresa_modulos em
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
-- 6. Catálogo gerado pelos manifestos.
-- ---------------------------------------------------------------------------
-- <<catalogo-gerado>>
-- Gerado por scripts/gerar-catalogo-sql.js a partir dos manifestos. Não edite à mão.
-- Fotografa as permissões que já existiam, para saber quais são novas.
DROP TABLE IF EXISTS pg_temp.catalogo_permissoes_antes;
CREATE TEMP TABLE catalogo_permissoes_antes ON COMMIT DROP AS SELECT id FROM public.permissoes;

INSERT INTO public.modulos (id, nome, categoria, obrigatorio, depende, versao_atual, estagio) VALUES
  ('admin', 'Administração', 'plataforma', true, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('diesel', 'Diesel', 'manutencao', false, ARRAY['frota', 'nucleo']::text[], '1.0.0', 'estavel'),
  ('estoque', 'Almoxarifado', 'suprimentos', false, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('frota', 'Frota & QR', 'manutencao', false, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('nucleo', 'Núcleo', 'plataforma', true, ARRAY[]::text[], '1.0.0', 'estavel'),
  ('os', 'Ordens & REP', 'manutencao', false, ARRAY['nucleo']::text[], '1.0.0', 'estavel'),
  ('painel', 'Indicadores', 'manutencao', false, ARRAY['nucleo', 'os']::text[], '1.0.0', 'estavel'),
  ('preventivas', 'Preventivas (SAP PM)', 'manutencao', false, ARRAY['frota', 'nucleo', 'os']::text[], '1.0.0', 'estavel')
ON CONFLICT (id) DO UPDATE SET
  nome = EXCLUDED.nome,
  categoria = EXCLUDED.categoria,
  obrigatorio = EXCLUDED.obrigatorio,
  depende = EXCLUDED.depende,
  versao_atual = EXCLUDED.versao_atual,
  estagio = EXCLUDED.estagio;

INSERT INTO public.permissoes (id, modulo_id, descricao) VALUES
  ('admin.modo_deus', 'admin', 'Editar tabelas no Controle Mestre'),
  ('admin.usuarios', 'admin', 'Gerir usuários e obras'),
  ('admin.ver', 'admin', 'Ver a administração'),
  ('diesel.gerenciar', 'diesel', 'Lançar, aceitar e conciliar diesel'),
  ('diesel.ver', 'diesel', 'Ver estoque, consumo e abastecimentos'),
  ('estoque.baixar', 'estoque', 'Dar baixa de peças'),
  ('estoque.catalogo', 'estoque', 'Cadastrar e editar o catálogo'),
  ('estoque.entrada', 'estoque', 'Lançar nota fiscal de entrada'),
  ('estoque.ver', 'estoque', 'Ver o almoxarifado'),
  ('frota.gerenciar', 'frota', 'Cadastrar, editar, transferir e corrigir leitura'),
  ('frota.lancar_leitura', 'frota', 'Lançar horímetro ou quilometragem pelo QR'),
  ('frota.ver', 'frota', 'Ver a frota, o ciclo de vida e as etiquetas QR'),
  ('nucleo.todos_locais', 'nucleo', 'Ver e lançar em todos os locais da empresa'),
  ('os.abrir', 'os', 'Abrir ordem de serviço'),
  ('os.classificar_rep', 'os', 'Classificar a falha e fazer a triagem do PCM'),
  ('os.executar', 'os', 'Executar, assumir e concluir ordem de serviço'),
  ('os.ver', 'os', 'Ver ordens de serviço e o quadro REP'),
  ('painel.ver', 'painel', 'Ver os indicadores'),
  ('preventivas.gerar_os', 'preventivas', 'Gerar ordem de serviço a partir do plano'),
  ('preventivas.gerenciar', 'preventivas', 'Criar e editar estratégias, listas e planos'),
  ('preventivas.ver', 'preventivas', 'Ver planos e a projeção'),
  ('relatorios.exportar', 'nucleo', 'Exportar e imprimir os relatórios da tela atual')
ON CONFLICT (id) DO UPDATE SET modulo_id = EXCLUDED.modulo_id, descricao = EXCLUDED.descricao;

-- Cargos padrão: o par entra só se a permissão é nova (não existia antes
-- deste bloco) ou se o cargo ainda não tem par nenhum (cargo recém-criado).
-- Par que a empresa tirou de propósito não volta numa migração futura.
INSERT INTO public.cargo_permissoes (empresa_id, cargo_codigo, permissao_id)
SELECT c.empresa_id, v.cargo, v.permissao
FROM (VALUES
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
  ('pcm', 'os.abrir'),
  ('pcm', 'os.classificar_rep'),
  ('pcm', 'os.executar'),
  ('pcm', 'os.ver'),
  ('pcm', 'painel.ver'),
  ('pcm', 'preventivas.gerar_os'),
  ('pcm', 'preventivas.gerenciar'),
  ('pcm', 'preventivas.ver'),
  ('pcm', 'relatorios.exportar')
) AS v(cargo, permissao)
JOIN public.cargos c ON c.codigo = v.cargo
WHERE v.permissao NOT IN (SELECT id FROM pg_temp.catalogo_permissoes_antes)
   OR NOT EXISTS (
     SELECT 1 FROM public.cargo_permissoes x
     WHERE x.empresa_id = c.empresa_id AND x.cargo_codigo = c.codigo
   )
ON CONFLICT (empresa_id, cargo_codigo, permissao_id) DO NOTHING;

DROP TABLE IF EXISTS pg_temp.catalogo_permissoes_antes;
-- <<fim-catalogo-gerado>>

-- ---------------------------------------------------------------------------
-- 7. Só na primeira aplicação: quem via todos os locais pelo NOME do cargo
--    (engenheiro, gestor) numa empresa sem a linha do cargo em cargos ganha a
--    linha e só o par nucleo.todos_locais. Nada além do acesso que já tinha.
--    Na empresa 1 os cargos já existem (0002) e isto não muda nada.
-- ---------------------------------------------------------------------------
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0007_permissoes_sem_cargo.sql') THEN
    INSERT INTO public.cargos (empresa_id, codigo, nome, sistema)
    SELECT DISTINCT p.empresa_id, lower(btrim(c)),
      CASE lower(btrim(c)) WHEN 'engenheiro' THEN 'Engenheiro de Manutenção' ELSE 'Gestor / Diretoria' END,
      true
    FROM public.perfis_usuarios p
    CROSS JOIN LATERAL jsonb_array_elements_text(coalesce(p.cargos_lista, '[]'::jsonb)) c
    WHERE p.empresa_id IS NOT NULL
      AND lower(btrim(c)) IN ('engenheiro', 'gestor')
      AND NOT EXISTS (
        SELECT 1 FROM public.cargos x WHERE x.empresa_id = p.empresa_id AND x.codigo = lower(btrim(c))
      )
    ON CONFLICT (empresa_id, codigo) DO NOTHING;

    INSERT INTO public.cargo_permissoes (empresa_id, cargo_codigo, permissao_id)
    SELECT c.empresa_id, c.codigo, 'nucleo.todos_locais'
    FROM public.cargos c
    WHERE c.codigo IN ('engenheiro', 'gestor')
    ON CONFLICT (empresa_id, cargo_codigo, permissao_id) DO NOTHING;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Registro
-- ---------------------------------------------------------------------------
INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)
VALUES ('plataforma', NULL, '0007_permissoes_sem_cargo.sql', md5('0007_permissoes_sem_cargo.sql'), current_user)
ON CONFLICT (escopo, arquivo) DO NOTHING;

DO $$ BEGIN
  IF has_function_privilege('anon', 'public.meu_perfil()', 'EXECUTE')
     OR has_function_privilege('anon', 'app.local_ok(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'app.avaliar_permissao(text, text[])', 'EXECUTE')
     OR has_function_privilege('authenticated', 'app.avaliar_permissao(text, text[])', 'EXECUTE') THEN
    RAISE EXCEPTION 'privilégio indevido depois da 0007';
  END IF;
  IF position('''admin''' IN pg_get_functiondef('app.avaliar_permissao(text, text[])'::regprocedure)) > 0
     OR position('''engenheiro''' IN pg_get_functiondef('app.local_ok(uuid)'::regprocedure)) > 0 THEN
    RAISE EXCEPTION 'ainda há nome de cargo em app.avaliar_permissao ou app.local_ok';
  END IF;
END $$;
