-- =============================================================================
-- 0007_permissoes_sem_cargo_reverter.sql — plataforma
-- Desfaz a 0007: app.avaliar_permissao volta ao texto da 0002 (admin pelo
-- nome), app.local_ok ao da 0004, meu_perfil ao da 0006 e a categoria ao
-- conjunto da 0002; sai a coluna cargos.todas_permissoes. Idempotente.
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Fica, de propósito: a permissão nucleo.todos_locais e os pares novos de
-- cargo_permissoes (inofensivos: o texto antigo já chamava app.pode para ela),
-- e o cargo admin criado nas empresas que não tinham.
-- Se algum módulo já usar categoria comercial ou financeiro, a restrição
-- antiga não volta: troque a categoria antes.
-- =============================================================================
SET search_path = '';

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
        'admin' = ANY (cargos.lista)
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
            EXISTS (
              SELECT 1
              FROM jsonb_array_elements_text(coalesce(u.cargos_lista, '[]'::jsonb)) c
              WHERE lower(btrim(c)) IN ('admin', 'engenheiro', 'gestor')
            )
            OR app.pode('nucleo.todos_locais')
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

REVOKE ALL ON FUNCTION public.meu_perfil() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meu_perfil() TO authenticated;

ALTER TABLE public.modulos DROP CONSTRAINT IF EXISTS modulos_categoria_chk;
ALTER TABLE public.modulos ADD CONSTRAINT modulos_categoria_chk
  CHECK (categoria IN ('manutencao', 'producao', 'suprimentos', 'pessoas', 'plataforma'));

ALTER TABLE public.cargos DROP COLUMN IF EXISTS todas_permissoes;

DELETE FROM public.migracoes_aplicadas
WHERE escopo = 'plataforma' AND arquivo = '0007_permissoes_sem_cargo.sql';
