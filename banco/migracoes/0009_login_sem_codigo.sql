-- =============================================================================
-- 0009_login_sem_codigo.sql — plataforma
-- O login pede só usuário e senha. resolver_login sem código de empresa
-- deixa de cair fixo na empresa 1: procura a pessoa em todas as empresas
-- ativas do banco e só devolve o e-mail se ela for única.
-- Com código (empresa_padrao do endereço, config.js) continua igual.
-- Pré-requisito: 0000 a 0008. Idempotente. Uma transação:
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Reversão: banco/migracoes/reverter/0009_login_sem_codigo_reverter.sql
-- resolver_login é exceção do portal (CLAUDE.md, regra 4): roda antes do
-- login, por isso não chama app.exigir.
-- =============================================================================
SET search_path = '';

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0008_base_comum.sql')
     OR to_regprocedure('public.resolver_login(text, text)') IS NULL THEN
    RAISE EXCEPTION 'Esquema inesperado: aplique a 0000 a 0008 antes da 0009';
  END IF;
END $$;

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
  -- Com código (atalho do endereço): só nessa empresa. Sem código: em todas
  -- as empresas ativas deste banco (um banco por cliente).
  IF v_codigo <> '' THEN
    SELECT e.id INTO v_empresa
    FROM public.empresas e
    WHERE upper(e.codigo) = v_codigo AND coalesce(e.ativa, true);
    IF NOT FOUND THEN RETURN NULL; END IF;
  END IF;
  SELECT count(*), min(u.email_login) INTO n, r
  FROM public.perfis_usuarios u
  JOIN public.empresas e ON e.id = u.empresa_id AND coalesce(e.ativa, true)
  WHERE (v_empresa IS NULL OR u.empresa_id = v_empresa)
    AND coalesce(u.ativo, true)
    AND u.auth_user_id IS NOT NULL
    AND u.email_login IS NOT NULL
    AND (
      lower(btrim(u.matricula)) = v
      OR lower(btrim(u.nome)) = v
      OR lower(split_part(btrim(u.nome), ' ', 1)) = v
    );
  -- Só uma pessoa: nome repetido (ou a mesma matrícula em duas empresas do
  -- mesmo banco) não entra; a pessoa usa a matrícula.
  IF n = 1 THEN RETURN r; END IF;
  RETURN NULL;
END
$function$;

REVOKE ALL ON FUNCTION public.resolver_login(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolver_login(text, text) TO anon, authenticated;

INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)
VALUES ('plataforma', NULL, '0009_login_sem_codigo.sql', md5('0009_login_sem_codigo.sql'), current_user)
ON CONFLICT (escopo, arquivo) DO NOTHING;

DO $$ BEGIN
  IF position('00000000-0000-0000-0000-000000000001' IN pg_get_functiondef('public.resolver_login(text, text)'::regprocedure)) > 0 THEN
    RAISE EXCEPTION 'resolver_login ainda cai fixo na empresa 1';
  END IF;
END $$;
