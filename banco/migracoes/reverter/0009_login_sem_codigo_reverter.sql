-- =============================================================================
-- 0009_login_sem_codigo_reverter.sql — plataforma
-- Desfaz a 0009: resolver_login volta ao texto da 0003 (sem código = empresa 1).
-- Idempotente.  psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- =============================================================================
SET search_path = '';

CREATE OR REPLACE FUNCTION public.resolver_login(p_texto text, p_empresa text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v text := lower(btrim(coalesce(p_texto, '')));
  v_codigo text := upper(btrim(coalesce(p_empresa, '')));
  v_empresa uuid;
  n int;
  r text;
BEGIN
  IF v = '' OR length(v) > 80 THEN RETURN NULL; END IF;
  IF v_codigo = '' THEN
    v_empresa := '00000000-0000-0000-0000-000000000001'::uuid;
  ELSE
    SELECT e.id INTO v_empresa
    FROM public.empresas e
    WHERE upper(e.codigo) = v_codigo AND e.ativa;
    IF NOT FOUND THEN RETURN NULL; END IF;
  END IF;
  SELECT count(*), min(u.email_login) INTO n, r
  FROM public.perfis_usuarios u
  WHERE u.empresa_id = v_empresa
    AND coalesce(u.ativo, true)
    AND u.auth_user_id IS NOT NULL
    AND u.email_login IS NOT NULL
    AND (
      lower(btrim(u.matricula)) = v
      OR lower(btrim(u.nome)) = v
      OR lower(split_part(btrim(u.nome), ' ', 1)) = v
    );
  IF n = 1 THEN RETURN r; END IF;
  RETURN NULL;
END
$function$;;

REVOKE ALL ON FUNCTION public.resolver_login(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolver_login(text, text) TO anon, authenticated;

DELETE FROM public.migracoes_aplicadas
WHERE escopo = 'plataforma' AND arquivo = '0009_login_sem_codigo.sql';
