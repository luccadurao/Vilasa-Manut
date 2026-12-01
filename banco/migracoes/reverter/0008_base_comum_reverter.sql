-- =============================================================================
-- 0008_base_comum_reverter.sql — plataforma
-- Desfaz a 0008: sai a ligação perfis_usuarios.pessoa_id, saem os cadastros
-- (pessoas, parceiros, centros_custo, unidades_medida, campos_extras) COM OS
-- DADOS que tiverem, saem fuso/moeda/locale de empresas e as permissões
-- nucleo.cadastros.*; meu_perfil volta ao texto da 0007. Idempotente.
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- ATENÇÃO: apaga dados de cadastro. Exporte antes se já houver uso real.
-- Com cadastro preenchido, só roda com a confirmação explícita, na mesma
-- transação e antes do resto: SET LOCAL app.reverter_apaga_dados = 'sim';
-- =============================================================================
SET search_path = '';

DO $$
DECLARE
  v_dados boolean := false;
BEGIN
  IF to_regclass('public.pessoas') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS (SELECT 1 FROM public.pessoas) OR EXISTS (SELECT 1 FROM public.parceiros)
             OR EXISTS (SELECT 1 FROM public.centros_custo) OR EXISTS (SELECT 1 FROM public.campos_extras)
             OR EXISTS (SELECT 1 FROM public.perfis_usuarios WHERE pessoa_id IS NOT NULL)' INTO v_dados;
  END IF;
  IF v_dados AND coalesce(current_setting('app.reverter_apaga_dados', true), '') <> 'sim' THEN
    RAISE EXCEPTION 'Reverter a 0008 apagaria cadastros preenchidos. Exporte e confirme com app.reverter_apaga_dados = sim.';
  END IF;
END $$;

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

REVOKE ALL ON FUNCTION public.meu_perfil() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meu_perfil() TO authenticated;

ALTER TABLE public.perfis_usuarios DROP CONSTRAINT IF EXISTS perfis_usuarios_pessoa_fkey;
DROP INDEX IF EXISTS public.perfis_usuarios_pessoa_id_idx;
ALTER TABLE public.perfis_usuarios DROP COLUMN IF EXISTS pessoa_id;

DROP TABLE IF EXISTS public.campos_extras;
DROP TABLE IF EXISTS public.unidades_medida;
DROP TABLE IF EXISTS public.centros_custo;
DROP TABLE IF EXISTS public.parceiros;
DROP TABLE IF EXISTS public.pessoas;
DROP FUNCTION IF EXISTS app.marcar_atualizado_em();
DROP FUNCTION IF EXISTS app.semear_unidades(uuid);
DROP TRIGGER IF EXISTS empresas_validar_fuso ON public.empresas;
DROP FUNCTION IF EXISTS app.validar_fuso_empresa();

ALTER TABLE public.empresas DROP CONSTRAINT IF EXISTS empresas_moeda_chk;
ALTER TABLE public.empresas DROP CONSTRAINT IF EXISTS empresas_locale_chk;
ALTER TABLE public.empresas DROP COLUMN IF EXISTS fuso;
ALTER TABLE public.empresas DROP COLUMN IF EXISTS moeda;
ALTER TABLE public.empresas DROP COLUMN IF EXISTS locale;

DELETE FROM public.cargo_permissoes WHERE permissao_id IN ('nucleo.cadastros.ver', 'nucleo.cadastros.editar');
DELETE FROM public.permissoes WHERE id IN ('nucleo.cadastros.ver', 'nucleo.cadastros.editar');

DELETE FROM public.migracoes_aplicadas
WHERE escopo = 'plataforma' AND arquivo = '0008_base_comum.sql';
