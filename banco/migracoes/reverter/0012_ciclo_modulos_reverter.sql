-- =============================================================================
-- Reversão da 0012_ciclo_modulos.sql.
-- Idempotente. Uma transação:
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Volta o meu_perfil da 0008, tira as RPCs da plataforma, as auxiliares do
-- operador e a regra de escopo, e devolve as assinaturas antigas (md5 do
-- nome) e a falta de registro da 0000 e da 0001. Nada de dado de negócio
-- muda: empresa_modulos e o histórico ficam como estão.
-- =============================================================================
SET search_path = '';

DROP FUNCTION IF EXISTS public.plataforma_definir_modulo(text, boolean, jsonb);
DROP FUNCTION IF EXISTS public.plataforma_modulos();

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

DROP FUNCTION IF EXISTS app.exigir_operador();
DROP FUNCTION IF EXISTS app.eh_operador();

ALTER TABLE public.migracoes_aplicadas DROP CONSTRAINT IF EXISTS migracoes_aplicadas_modulo_chk;

DELETE FROM public.migracoes_aplicadas WHERE aplicado_por = 'registro retroativo';
UPDATE public.migracoes_aplicadas SET checksum = md5(arquivo)
WHERE escopo = 'plataforma' AND arquivo < '0012' AND checksum IS DISTINCT FROM md5(arquivo);

DELETE FROM public.migracoes_aplicadas WHERE arquivo = '0012_ciclo_modulos.sql';
