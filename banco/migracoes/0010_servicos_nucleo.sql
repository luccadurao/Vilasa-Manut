-- =============================================================================
-- 0010_servicos_nucleo.sql — plataforma
-- Fase 4b-2 do núcleo: serviços comuns que qualquer módulo usa (manutenção,
-- vendas, RH, financeiro), sempre por empresa.
-- Pré-requisito: 0000 a 0009 e o Storage do Supabase (schema storage).
-- Idempotente. Uma transação:
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Reversão: banco/migracoes/reverter/0010_servicos_nucleo_reverter.sql
--
-- O que faz:
--   1. Numeração: numeracoes + app.proximo_numero(empresa, serie) e o
--      trigger genérico app.numerar(serie, coluna) para tabela de módulo.
--      Sem buraco (o rollback desfaz o número junto) e sem colisão (a linha
--      da série fica travada até o fim da transação). A OS atual não muda.
--   2. Auditoria: auditoria + trigger genérico app.auditar(), gravado pelo
--      banco (o app não grava nem apaga). app.auditar_tabela(tabela) liga o
--      trigger numa tabela. Ligado nos cadastros do núcleo, feriados, turnos
--      e anexos. Leitura com nucleo.auditoria.ver.
--   3. Anexos: tabela anexos + bucket privado "anexos" no Storage (10 MB,
--      imagem e PDF). Caminho <empresa_id>/<modulo>/<tabela>/<registro>/<arquivo>.
--      Só a própria empresa, só módulo ligado, nucleo.anexos.ver/enviar E a
--      permissão de ver do módulo dono (<modulo>.ver; nucleo.cadastros.ver
--      para anexo do próprio núcleo): app.pode_anexo(modulo, acao).
--      Nada é apagado pelo app: o anexo é inativado.
--   4. Notificações: notificacoes (para um perfil ou para um cargo) e
--      notificacoes_lidas. Cada um lê só as suas. Publica pela RPC
--      notificar (nucleo.notificacoes.enviar) ou por app.notificar, dentro
--      de uma RPC de módulo.
--   5. Calendário: feriados (da empresa ou de um local) e turnos; qualquer
--      usuário da empresa lê, nucleo.cadastros.editar grava.
--      dia_util(data, local) diz se a data é dia útil.
--   6. Catálogo gerado pelos manifestos (nucleo.auditoria.ver,
--      nucleo.anexos.ver/enviar, nucleo.notificacoes.enviar).
--
-- Exceções à regra do exigir (CLAUDE.md, regra 4), de propósito:
--   - app.auditar e app.numerar são funções de trigger: rodam dentro da
--     gravação que a RLS da própria tabela já autorizou;
--   - app.perfil_atual e app.pode_anexo são auxiliares das políticas (como
--     app.empresa_atual, app.pode e app.modulo_ativo).
-- =============================================================================
SET search_path = '';

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0009_login_sem_codigo.sql')
     OR to_regclass('public.pessoas') IS NULL
     OR to_regprocedure('app.pode(text)') IS NULL
     OR to_regprocedure('app.cargos()') IS NULL THEN
    RAISE EXCEPTION 'Esquema inesperado: aplique a 0000 a 0009 antes da 0010';
  END IF;
  IF to_regclass('storage.objects') IS NULL OR to_regclass('storage.buckets') IS NULL
     OR to_regprocedure('storage.foldername(text)') IS NULL THEN
    RAISE EXCEPTION 'Falta o Storage do Supabase (storage.objects, storage.buckets, storage.foldername)';
  END IF;
END $$;

-- Perfil da sessão (id de perfis_usuarios). Auxiliar das políticas.
CREATE OR REPLACE FUNCTION app.perfil_atual()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT p.id
  FROM public.perfis_usuarios p
  WHERE p.auth_user_id = auth.uid()
    AND coalesce(p.ativo, true)
  LIMIT 1
$function$;
REVOKE ALL ON FUNCTION app.perfil_atual() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION app.perfil_atual() TO authenticated;

-- ---------------------------------------------------------------------------
-- 1. Numeração.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.numeracoes (
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  serie text NOT NULL,
  ultimo bigint NOT NULL DEFAULT 0,
  atualizado_em timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (empresa_id, serie)
);

-- Próximo número da série na empresa. Interna: chamada por app.numerar ou
-- por RPC de módulo (SECURITY DEFINER), nunca direto pelo app.
CREATE OR REPLACE FUNCTION app.proximo_numero(p_empresa uuid, p_serie text)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v bigint;
BEGIN
  IF p_empresa IS NULL THEN
    RAISE EXCEPTION 'numeração sem empresa' USING ERRCODE = 'not_null_violation';
  END IF;
  INSERT INTO public.numeracoes AS n (empresa_id, serie, ultimo, atualizado_em)
  VALUES (p_empresa, p_serie, 1, now())
  ON CONFLICT (empresa_id, serie) DO UPDATE
    SET ultimo = n.ultimo + 1, atualizado_em = now()
  RETURNING n.ultimo INTO v;
  RETURN v;
END
$function$;
REVOKE ALL ON FUNCTION app.proximo_numero(uuid, text) FROM PUBLIC, anon, authenticated, service_role;

-- Trigger BEFORE INSERT de tabela de módulo:
--   CREATE TRIGGER x_numerar BEFORE INSERT ON public.x
--     FOR EACH ROW EXECUTE FUNCTION app.numerar('<modulo>.<serie>', '<coluna>');
-- Só preenche a coluna se ela vier vazia.
CREATE OR REPLACE FUNCTION app.numerar()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_serie text := TG_ARGV[0];
  v_coluna text := TG_ARGV[1];
  v_linha jsonb := to_jsonb(NEW);
BEGIN
  IF TG_OP <> 'INSERT' OR TG_WHEN <> 'BEFORE' OR TG_NARGS <> 2 THEN
    RAISE EXCEPTION 'app.numerar: use BEFORE INSERT com (serie, coluna)';
  END IF;
  IF NOT (v_linha ? v_coluna) THEN
    RAISE EXCEPTION 'app.numerar: % não tem a coluna %', TG_TABLE_NAME, v_coluna;
  END IF;
  IF v_linha -> v_coluna = 'null'::jsonb THEN
    NEW := jsonb_populate_record(NEW, jsonb_build_object(
      v_coluna, app.proximo_numero((v_linha ->> 'empresa_id')::uuid, v_serie)));
  END IF;
  RETURN NEW;
END
$function$;
REVOKE ALL ON FUNCTION app.numerar() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Auditoria.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.auditoria (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  empresa_id uuid NOT NULL,
  tabela text NOT NULL,
  registro_id text,
  acao text NOT NULL,
  antes jsonb,
  depois jsonb,
  auth_user_id uuid,
  em timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS auditoria_registro_idx ON public.auditoria (empresa_id, tabela, registro_id, em DESC);

-- Grava a mudança da linha. A empresa vem da própria linha; linha sem
-- empresa_id não é auditada (o trigger só entra em tabela de negócio).
-- UPDATE que só mexe em atualizado_em não gera registro.
CREATE OR REPLACE FUNCTION app.auditar()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  -- Coluna de senha nunca vai para o histórico.
  v_antes jsonb := CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN to_jsonb(OLD) - 'senha' - 'senha_acesso' END;
  v_depois jsonb := CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN to_jsonb(NEW) - 'senha' - 'senha_acesso' END;
  v_linha jsonb := coalesce(v_depois, v_antes);
BEGIN
  IF TG_OP = 'UPDATE' AND (v_antes - 'atualizado_em') = (v_depois - 'atualizado_em') THEN
    RETURN NULL;
  END IF;
  IF v_linha ->> 'empresa_id' IS NULL THEN
    RETURN NULL;
  END IF;
  INSERT INTO public.auditoria (empresa_id, tabela, registro_id, acao, antes, depois, auth_user_id)
  VALUES ((v_linha ->> 'empresa_id')::uuid, TG_TABLE_NAME, v_linha ->> 'id', TG_OP, v_antes, v_depois, auth.uid());
  RETURN NULL;
END
$function$;
REVOKE ALL ON FUNCTION app.auditar() FROM PUBLIC, anon, authenticated, service_role;

-- Liga a auditoria numa tabela (idempotente). Para módulo usar na própria
-- migração: SELECT app.auditar_tabela('public.minha_tabela');
-- Recusa tabela de login e a própria auditoria.
CREATE OR REPLACE FUNCTION app.auditar_tabela(p_tabela regclass)
RETURNS void
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF p_tabela IN ('public.perfis_usuarios'::regclass, 'public.auditoria'::regclass) THEN
    RAISE EXCEPTION 'app.auditar_tabela: % não pode ser auditada por este trigger', p_tabela;
  END IF;
  EXECUTE format('DROP TRIGGER IF EXISTS auditoria ON %s', p_tabela);
  EXECUTE format('CREATE TRIGGER auditoria AFTER INSERT OR UPDATE OR DELETE ON %s
                  FOR EACH ROW EXECUTE FUNCTION app.auditar()', p_tabela);
END
$function$;
REVOKE ALL ON FUNCTION app.auditar_tabela(regclass) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. Anexos.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.anexos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  modulo_id text NOT NULL,
  tabela text NOT NULL,
  registro_id text NOT NULL,
  caminho text NOT NULL,
  nome text NOT NULL,
  tipo_mime text NOT NULL,
  tamanho bigint NOT NULL,
  criado_por uuid DEFAULT auth.uid(),
  ativo boolean NOT NULL DEFAULT true,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS anexos_registro_idx ON public.anexos (empresa_id, modulo_id, tabela, registro_id);
CREATE INDEX IF NOT EXISTS anexos_modulo_idx ON public.anexos (modulo_id);

-- ---------------------------------------------------------------------------
-- 4. Notificações.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.notificacoes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  modulo_id text NOT NULL,
  para_perfil uuid,
  para_cargo text,
  titulo text NOT NULL,
  texto text,
  link jsonb,
  criado_por uuid DEFAULT auth.uid(),
  criado_em timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS notificacoes_perfil_idx ON public.notificacoes (empresa_id, para_perfil, criado_em DESC);
CREATE INDEX IF NOT EXISTS notificacoes_cargo_idx ON public.notificacoes (empresa_id, para_cargo, criado_em DESC);
CREATE INDEX IF NOT EXISTS notificacoes_modulo_idx ON public.notificacoes (modulo_id);

CREATE TABLE IF NOT EXISTS public.notificacoes_lidas (
  notificacao_id uuid NOT NULL,
  perfil_id uuid NOT NULL DEFAULT app.perfil_atual(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  lida_em timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (notificacao_id, perfil_id)
);
CREATE INDEX IF NOT EXISTS notificacoes_lidas_perfil_idx ON public.notificacoes_lidas (perfil_id);
CREATE INDEX IF NOT EXISTS notificacoes_lidas_empresa_idx ON public.notificacoes_lidas (empresa_id, notificacao_id);

-- ---------------------------------------------------------------------------
-- 5. Calendário.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.feriados (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  data date NOT NULL,
  nome text NOT NULL,
  local_id uuid,
  ativo boolean NOT NULL DEFAULT true,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS feriados_data_idx ON public.feriados (empresa_id, data);
CREATE INDEX IF NOT EXISTS feriados_local_idx ON public.feriados (local_id) WHERE local_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.turnos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  nome text NOT NULL,
  -- Dias da semana: 0 = domingo … 6 = sábado.
  dias smallint[] NOT NULL DEFAULT ARRAY[1, 2, 3, 4, 5]::smallint[],
  inicio time NOT NULL,
  fim time NOT NULL,
  ativo boolean NOT NULL DEFAULT true,
  extras jsonb NOT NULL DEFAULT '{}'::jsonb,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);

-- Restrições (com nome, criadas só se faltam).
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('numeracoes', 'numeracoes_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('numeracoes', 'numeracoes_serie_chk', 'CHECK (serie ~ ''^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$'')'),
    ('auditoria', 'auditoria_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('auditoria', 'auditoria_acao_chk', 'CHECK (acao IN (''INSERT'', ''UPDATE'', ''DELETE''))'),
    ('anexos', 'anexos_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('anexos', 'anexos_modulo_fkey', 'FOREIGN KEY (modulo_id) REFERENCES public.modulos(id)'),
    ('anexos', 'anexos_caminho_key', 'UNIQUE (caminho)'),
    ('anexos', 'anexos_caminho_chk', 'CHECK (caminho = empresa_id::text || ''/'' || modulo_id || ''/'' || tabela || ''/'' || registro_id || ''/'' || split_part(caminho, ''/'', 5) AND split_part(caminho, ''/'', 5) <> '''' AND split_part(caminho, ''/'', 6) = '''')'),
    ('anexos', 'anexos_tabela_chk', 'CHECK (tabela ~ ''^[a-z][a-z0-9_]{0,62}$'' AND registro_id ~ ''^[A-Za-z0-9_-]{1,64}$'')'),
    ('anexos', 'anexos_tamanho_chk', 'CHECK (tamanho > 0 AND tamanho <= 10485760)'),
    ('anexos', 'anexos_tipo_chk', 'CHECK (tipo_mime IN (''image/png'', ''image/jpeg'', ''image/webp'', ''image/gif'', ''application/pdf''))'),
    ('anexos', 'anexos_nome_chk', 'CHECK (btrim(nome) <> '''' AND length(nome) <= 200)'),
    ('notificacoes', 'notificacoes_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('notificacoes', 'notificacoes_empresa_id_id_key', 'UNIQUE (empresa_id, id)'),
    ('notificacoes', 'notificacoes_modulo_fkey', 'FOREIGN KEY (modulo_id) REFERENCES public.modulos(id)'),
    ('notificacoes', 'notificacoes_destino_chk', 'CHECK ((para_perfil IS NULL) <> (para_cargo IS NULL))'),
    ('notificacoes', 'notificacoes_cargo_chk', 'CHECK (para_cargo IS NULL OR para_cargo = lower(btrim(para_cargo)))'),
    ('notificacoes', 'notificacoes_titulo_chk', 'CHECK (btrim(titulo) <> '''' AND length(titulo) <= 200 AND length(coalesce(texto, '''')) <= 2000)'),
    ('notificacoes_lidas', 'notificacoes_lidas_notificacao_fkey', 'FOREIGN KEY (empresa_id, notificacao_id) REFERENCES public.notificacoes(empresa_id, id) ON DELETE CASCADE'),
    ('notificacoes_lidas', 'notificacoes_lidas_perfil_fkey', 'FOREIGN KEY (perfil_id) REFERENCES public.perfis_usuarios(id) ON DELETE CASCADE'),
    ('feriados', 'feriados_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('feriados', 'feriados_local_fkey', 'FOREIGN KEY (local_id) REFERENCES public.locais(id) ON DELETE CASCADE'),
    ('feriados', 'feriados_data_key', 'UNIQUE NULLS NOT DISTINCT (empresa_id, data, local_id)'),
    ('feriados', 'feriados_nome_chk', 'CHECK (btrim(nome) <> '''')'),
    ('turnos', 'turnos_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('turnos', 'turnos_nome_key', 'UNIQUE (empresa_id, nome)'),
    ('turnos', 'turnos_nome_chk', 'CHECK (btrim(nome) <> '''')'),
    ('turnos', 'turnos_dias_chk', 'CHECK (cardinality(dias) >= 1 AND dias <@ ARRAY[0, 1, 2, 3, 4, 5, 6]::smallint[])')
  ) AS v(tabela, nome, definicao) LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = r.nome AND conrelid = format('public.%I', r.tabela)::regclass
    ) THEN
      EXECUTE format('ALTER TABLE public.%I ADD CONSTRAINT %I %s', r.tabela, r.nome, r.definicao);
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- RLS: só a própria empresa. Sem DELETE para o app.
-- ---------------------------------------------------------------------------
ALTER TABLE public.numeracoes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS numeracoes_ver ON public.numeracoes;
CREATE POLICY numeracoes_ver ON public.numeracoes
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.ver')));

ALTER TABLE public.auditoria ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS auditoria_ver ON public.auditoria;
CREATE POLICY auditoria_ver ON public.auditoria
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.auditoria.ver')));

-- Anexo: nucleo.anexos.<acao> E ver o módulo dono (que precisa estar ligado).
-- Um anexo de RH não aparece para quem não vê RH.
CREATE OR REPLACE FUNCTION app.pode_anexo(p_modulo text, p_acao text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT coalesce(p_acao IN ('ver', 'enviar'), false)
    AND p_modulo IS NOT NULL
    AND app.modulo_ativo(p_modulo)
    AND app.pode('nucleo.anexos.' || p_acao)
    AND app.pode(CASE WHEN p_modulo = 'nucleo' THEN 'nucleo.cadastros.ver' ELSE p_modulo || '.ver' END)
$function$;
REVOKE ALL ON FUNCTION app.pode_anexo(text, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION app.pode_anexo(text, text) TO authenticated;

ALTER TABLE public.anexos ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS anexos_ver ON public.anexos;
CREATE POLICY anexos_ver ON public.anexos
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND app.pode_anexo(modulo_id, 'ver'));
DROP POLICY IF EXISTS anexos_inserir ON public.anexos;
CREATE POLICY anexos_inserir ON public.anexos
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND app.pode_anexo(modulo_id, 'enviar')
              AND criado_por = (SELECT auth.uid()));
DROP POLICY IF EXISTS anexos_alterar ON public.anexos;
CREATE POLICY anexos_alterar ON public.anexos
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND app.pode_anexo(modulo_id, 'enviar'))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND app.pode_anexo(modulo_id, 'enviar'));

-- O app só pode inativar (ou reativar) um anexo: o resto da linha é fixo.
CREATE OR REPLACE FUNCTION app.anexo_so_inativa()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF (to_jsonb(NEW) - 'ativo' - 'atualizado_em') <> (to_jsonb(OLD) - 'ativo' - 'atualizado_em') THEN
    RAISE EXCEPTION 'anexo: só o campo ativo muda depois de enviado' USING ERRCODE = 'check_violation';
  END IF;
  NEW.atualizado_em := now();
  RETURN NEW;
END
$function$;
REVOKE ALL ON FUNCTION app.anexo_so_inativa() FROM PUBLIC, anon;
DROP TRIGGER IF EXISTS anexos_so_inativa ON public.anexos;
CREATE TRIGGER anexos_so_inativa BEFORE UPDATE ON public.anexos
  FOR EACH ROW EXECUTE FUNCTION app.anexo_so_inativa();

ALTER TABLE public.notificacoes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS notificacoes_ver ON public.notificacoes;
CREATE POLICY notificacoes_ver ON public.notificacoes
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual())
         AND (para_perfil = (SELECT app.perfil_atual())
              OR para_cargo = ANY ((SELECT app.cargos())::text[])));

ALTER TABLE public.notificacoes_lidas ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS notificacoes_lidas_ver ON public.notificacoes_lidas;
CREATE POLICY notificacoes_lidas_ver ON public.notificacoes_lidas
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND perfil_id = (SELECT app.perfil_atual()));
DROP POLICY IF EXISTS notificacoes_lidas_marcar ON public.notificacoes_lidas;
-- Só marca o que pode ver (a subconsulta passa pela RLS de notificacoes).
CREATE POLICY notificacoes_lidas_marcar ON public.notificacoes_lidas
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND perfil_id = (SELECT app.perfil_atual())
              AND EXISTS (SELECT 1 FROM public.notificacoes n WHERE n.id = notificacao_id));

ALTER TABLE public.feriados ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS feriados_ver ON public.feriados;
CREATE POLICY feriados_ver ON public.feriados
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()));
DROP POLICY IF EXISTS feriados_inserir ON public.feriados;
CREATE POLICY feriados_inserir ON public.feriados
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar'))
              AND (local_id IS NULL OR EXISTS (
                SELECT 1 FROM public.locais l WHERE l.id = local_id AND l.empresa_id = (SELECT app.empresa_atual()))));
DROP POLICY IF EXISTS feriados_alterar ON public.feriados;
CREATE POLICY feriados_alterar ON public.feriados
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar'))
              AND (local_id IS NULL OR EXISTS (
                SELECT 1 FROM public.locais l WHERE l.id = local_id AND l.empresa_id = (SELECT app.empresa_atual()))));
DROP TRIGGER IF EXISTS feriados_atualizado_em ON public.feriados;
CREATE TRIGGER feriados_atualizado_em BEFORE UPDATE ON public.feriados
  FOR EACH ROW EXECUTE FUNCTION app.marcar_atualizado_em();

ALTER TABLE public.turnos ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS turnos_ver ON public.turnos;
CREATE POLICY turnos_ver ON public.turnos
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()));
DROP POLICY IF EXISTS turnos_inserir ON public.turnos;
CREATE POLICY turnos_inserir ON public.turnos
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP POLICY IF EXISTS turnos_alterar ON public.turnos;
CREATE POLICY turnos_alterar ON public.turnos
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP TRIGGER IF EXISTS turnos_atualizado_em ON public.turnos;
CREATE TRIGGER turnos_atualizado_em BEFORE UPDATE ON public.turnos
  FOR EACH ROW EXECUTE FUNCTION app.marcar_atualizado_em();

-- Privilégios: o app lê; grava só onde a política deixa; ninguém apaga.
REVOKE ALL ON TABLE public.numeracoes, public.auditoria, public.anexos, public.notificacoes,
  public.notificacoes_lidas, public.feriados, public.turnos FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.numeracoes, public.auditoria, public.notificacoes TO authenticated;
GRANT SELECT, INSERT ON TABLE public.notificacoes_lidas TO authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.anexos, public.feriados, public.turnos TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.numeracoes, public.auditoria, public.anexos,
  public.notificacoes, public.notificacoes_lidas, public.feriados, public.turnos TO service_role;

-- Auditoria ligada nos cadastros do núcleo, no calendário e nos anexos.
SELECT app.auditar_tabela(t::regclass)
FROM unnest(ARRAY['public.pessoas', 'public.parceiros', 'public.centros_custo', 'public.unidades_medida',
                  'public.campos_extras', 'public.feriados', 'public.turnos', 'public.anexos']) AS t;

-- ---------------------------------------------------------------------------
-- Notificar: RPC do app (com permissão) e função interna (para RPC de módulo).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.notificar(
  p_empresa uuid, p_modulo text, p_titulo text, p_texto text DEFAULT NULL,
  p_para_perfil uuid DEFAULT NULL, p_para_cargo text DEFAULT NULL, p_link jsonb DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
BEGIN
  -- Link: só {"tela": "...", "id": "..."} (textos curtos), nunca URL solta.
  IF p_link IS NOT NULL AND (
       jsonb_typeof(p_link) <> 'object'
       OR EXISTS (SELECT 1 FROM jsonb_each(p_link) e
                  WHERE e.key NOT IN ('tela', 'id') OR jsonb_typeof(e.value) <> 'string'
                     OR length(e.value #>> '{}') > 100)) THEN
    RAISE EXCEPTION 'notificar: link aceita só as chaves tela e id, em texto' USING ERRCODE = 'check_violation';
  END IF;
  IF p_para_perfil IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.perfis_usuarios p WHERE p.id = p_para_perfil AND p.empresa_id = p_empresa
  ) THEN
    RAISE EXCEPTION 'notificar: perfil de outra empresa ou inexistente' USING ERRCODE = 'foreign_key_violation';
  END IF;
  INSERT INTO public.notificacoes (empresa_id, modulo_id, para_perfil, para_cargo, titulo, texto, link)
  VALUES (p_empresa, p_modulo, p_para_perfil, lower(btrim(p_para_cargo)), btrim(p_titulo), p_texto, p_link)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$function$;
REVOKE ALL ON FUNCTION app.notificar(uuid, text, text, text, uuid, text, jsonb) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.notificar(
  p_modulo text, p_titulo text, p_texto text DEFAULT NULL,
  p_para_perfil uuid DEFAULT NULL, p_para_cargo text DEFAULT NULL, p_link jsonb DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM app.exigir('nucleo.notificacoes.enviar');
  IF NOT app.modulo_ativo(p_modulo) THEN
    RAISE EXCEPTION 'notificar: módulo % não está ligado', p_modulo USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN app.notificar(app.empresa_atual(), p_modulo, p_titulo, p_texto, p_para_perfil, p_para_cargo, p_link);
END
$function$;
REVOKE ALL ON FUNCTION public.notificar(text, text, text, uuid, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.notificar(text, text, text, uuid, text, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- Dia útil: segunda a sexta, fora dos feriados da empresa (e do local, se
-- informado). Roda com a RLS de quem chama (feriados: a própria empresa).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dia_util(p_data date, p_local uuid DEFAULT NULL)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path TO ''
AS $function$
  SELECT p_data IS NOT NULL
    AND extract(isodow FROM p_data) < 6
    AND NOT EXISTS (
      SELECT 1 FROM public.feriados f
      WHERE f.empresa_id = app.empresa_atual()
        AND f.ativo
        AND f.data = p_data
        AND (f.local_id IS NULL OR f.local_id = p_local)
    )
$function$;
REVOKE ALL ON FUNCTION public.dia_util(date, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dia_util(date, uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- Storage: bucket privado "anexos" e as políticas dele.
-- 1ª pasta = empresa da sessão; 2ª = módulo; app.pode_anexo decide.
-- Sem UPDATE/DELETE: arquivo enviado não é trocado nem apagado pelo app.
-- ---------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('anexos', 'anexos', false, 10485760,
        ARRAY['image/png', 'image/jpeg', 'image/webp', 'image/gif', 'application/pdf']::text[])
ON CONFLICT (id) DO NOTHING;
-- Não atualiza um bucket que já existe (o Supabase barra mudar colunas de
-- controle fora do papel do Storage); a conferência final exige que seja privado.

DROP POLICY IF EXISTS plataforma_anexos_ver ON storage.objects;
CREATE POLICY plataforma_anexos_ver ON storage.objects
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (bucket_id = 'anexos'
         AND (storage.foldername(name))[1] = (SELECT app.empresa_atual())::text
         AND app.pode_anexo((storage.foldername(name))[2], 'ver'));
DROP POLICY IF EXISTS plataforma_anexos_enviar ON storage.objects;
CREATE POLICY plataforma_anexos_enviar ON storage.objects
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'anexos'
              AND (storage.foldername(name))[1] = (SELECT app.empresa_atual())::text
              AND app.pode_anexo((storage.foldername(name))[2], 'enviar'));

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
  ('nucleo.anexos.enviar', 'nucleo', 'Enviar e inativar anexos'),
  ('nucleo.anexos.ver', 'nucleo', 'Ver e baixar anexos (fotos e documentos)'),
  ('nucleo.auditoria.ver', 'nucleo', 'Ver o histórico de alterações (quem mudou o quê)'),
  ('nucleo.cadastros.editar', 'nucleo', 'Criar, editar e inativar os cadastros comuns'),
  ('nucleo.cadastros.ver', 'nucleo', 'Ver os cadastros comuns (pessoas, parceiros, centros de custo, unidades)'),
  ('nucleo.notificacoes.enviar', 'nucleo', 'Enviar avisos para pessoas e cargos'),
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
-- Registro e conferência final.
-- ---------------------------------------------------------------------------
INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)
VALUES ('plataforma', NULL, '0010_servicos_nucleo.sql', md5('0010_servicos_nucleo.sql'), current_user)
ON CONFLICT (escopo, arquivo) DO NOTHING;

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['numeracoes', 'auditoria', 'anexos', 'notificacoes', 'notificacoes_lidas', 'feriados', 'turnos'] LOOP
    IF has_table_privilege('anon', format('public.%I', t), 'SELECT, INSERT, UPDATE, DELETE')
       OR has_table_privilege('authenticated', format('public.%I', t), 'DELETE, TRUNCATE, REFERENCES, TRIGGER') THEN
      RAISE EXCEPTION 'privilégio indevido em public.%', t;
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = format('public.%I', t)::regclass) THEN
      RAISE EXCEPTION 'RLS desligado em public.%', t;
    END IF;
  END LOOP;
  IF has_table_privilege('authenticated', 'public.auditoria', 'INSERT, UPDATE')
     OR has_table_privilege('authenticated', 'public.notificacoes', 'INSERT, UPDATE')
     OR has_table_privilege('authenticated', 'public.numeracoes', 'INSERT, UPDATE') THEN
    RAISE EXCEPTION 'o app não pode gravar direto em auditoria, notificacoes ou numeracoes';
  END IF;
  -- O bucket pode já existir (ON CONFLICT DO NOTHING): confere que segura o
  -- mesmo que a tabela anexos (privado, até 10 MB, só imagem e PDF).
  IF NOT EXISTS (
    SELECT 1 FROM storage.buckets
    WHERE id = 'anexos' AND public = false
      AND file_size_limit IS NOT NULL AND file_size_limit <= 10485760
      AND allowed_mime_types IS NOT NULL
      AND allowed_mime_types <@ ARRAY['image/png', 'image/jpeg', 'image/webp', 'image/gif', 'application/pdf']::text[]
  ) THEN
    RAISE EXCEPTION 'o bucket anexos precisa ser privado, até 10 MB e só imagem/PDF: ajuste o bucket pelo painel do Supabase';
  END IF;
END $$;
