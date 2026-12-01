-- =============================================================================
-- 0008_base_comum.sql — plataforma
-- Fase 4b-1 do núcleo: cadastros comuns a todo módulo (manutenção, vendas,
-- RH, financeiro) e dados regionais da empresa.
-- Pré-requisito: 0000 a 0007. Idempotente. Uma transação:
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- Reversão: banco/migracoes/reverter/0008_base_comum_reverter.sql
--
-- O que faz:
--   1. empresas: fuso, moeda e locale (padrão America/Sao_Paulo, BRL, pt-BR).
--   2. Cadastros do núcleo, todos com empresa_id, RLS, ativo, extras e nada
--      apagável pelo app (sem DELETE para authenticated):
--        pessoas, parceiros, centros_custo, unidades_medida e campos_extras
--        (o esquema do extras de cada cadastro, por empresa).
--      perfis_usuarios.pessoa_id liga o login à pessoa (opcional).
--   3. Leitura exige nucleo.cadastros.ver; gravação, nucleo.cadastros.editar.
--      Sempre só da própria empresa.
--   4. Unidades de medida comuns semeadas em cada empresa (primeira aplicação).
--   5. meu_perfil devolve fuso, moeda e locale da empresa e o pessoa_id.
--   6. Catálogo gerado pelos manifestos (permissões nucleo.cadastros.*).
--
-- O que NÃO faz (fase 4b-2): numeração, auditoria, anexos, notificações e
-- calendário.
-- =============================================================================
SET search_path = '';

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0007_permissoes_sem_cargo.sql')
     OR to_regprocedure('app.pode(text)') IS NULL
     OR to_regprocedure('app.empresa_atual()') IS NULL THEN
    RAISE EXCEPTION 'Esquema inesperado: aplique a 0000 a 0007 antes da 0008';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 1. Dados regionais da empresa.
-- ---------------------------------------------------------------------------
ALTER TABLE public.empresas ADD COLUMN IF NOT EXISTS fuso text NOT NULL DEFAULT 'America/Sao_Paulo';
ALTER TABLE public.empresas ADD COLUMN IF NOT EXISTS moeda text NOT NULL DEFAULT 'BRL';
ALTER TABLE public.empresas ADD COLUMN IF NOT EXISTS locale text NOT NULL DEFAULT 'pt-BR';

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'empresas_moeda_chk' AND conrelid = 'public.empresas'::regclass) THEN
    ALTER TABLE public.empresas ADD CONSTRAINT empresas_moeda_chk CHECK (moeda ~ '^[A-Z]{3}$');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'empresas_locale_chk' AND conrelid = 'public.empresas'::regclass) THEN
    ALTER TABLE public.empresas ADD CONSTRAINT empresas_locale_chk CHECK (locale ~ '^[a-z]{2,3}(-[A-Z]{2})?$');
  END IF;
END $$;

-- Fuso só de um nome que o Postgres conhece (fuso inválido quebraria a tela).
CREATE OR REPLACE FUNCTION app.validar_fuso_empresa()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = NEW.fuso) THEN
    RAISE EXCEPTION 'Fuso desconhecido: %', NEW.fuso USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END
$function$;
REVOKE ALL ON FUNCTION app.validar_fuso_empresa() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS empresas_validar_fuso ON public.empresas;
CREATE TRIGGER empresas_validar_fuso BEFORE INSERT OR UPDATE OF fuso ON public.empresas
  FOR EACH ROW EXECUTE FUNCTION app.validar_fuso_empresa();

-- ---------------------------------------------------------------------------
-- 2. Cadastros.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.marcar_atualizado_em()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  NEW.atualizado_em := now();
  RETURN NEW;
END
$function$;

CREATE TABLE IF NOT EXISTS public.pessoas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  nome text NOT NULL,
  documento text,
  matricula text,
  email text,
  telefone text,
  ativo boolean NOT NULL DEFAULT true,
  extras jsonb NOT NULL DEFAULT '{}'::jsonb,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.parceiros (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  nome text NOT NULL,
  documento text,
  tipos text[] NOT NULL DEFAULT ARRAY['fornecedor']::text[],
  contato text,
  email text,
  telefone text,
  ativo boolean NOT NULL DEFAULT true,
  extras jsonb NOT NULL DEFAULT '{}'::jsonb,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.centros_custo (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  codigo text NOT NULL,
  nome text NOT NULL,
  pai_id uuid,
  ativo boolean NOT NULL DEFAULT true,
  extras jsonb NOT NULL DEFAULT '{}'::jsonb,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.unidades_medida (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  sigla text NOT NULL,
  nome text NOT NULL,
  grandeza text NOT NULL DEFAULT 'quantidade',
  ativo boolean NOT NULL DEFAULT true,
  extras jsonb NOT NULL DEFAULT '{}'::jsonb,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.campos_extras (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL DEFAULT app.empresa_atual(),
  entidade text NOT NULL,
  chave text NOT NULL,
  rotulo text NOT NULL,
  tipo text NOT NULL DEFAULT 'texto',
  obrigatorio boolean NOT NULL DEFAULT false,
  opcoes jsonb NOT NULL DEFAULT '[]'::jsonb,
  ordem integer NOT NULL DEFAULT 0,
  ativo boolean NOT NULL DEFAULT true,
  extras jsonb NOT NULL DEFAULT '{}'::jsonb,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.perfis_usuarios ADD COLUMN IF NOT EXISTS pessoa_id uuid;

-- Restrições (com nome, criadas só se faltam).
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('pessoas', 'pessoas_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('pessoas', 'pessoas_empresa_id_id_key', 'UNIQUE (empresa_id, id)'),
    ('pessoas', 'pessoas_nome_chk', 'CHECK (btrim(nome) <> '''')'),
    ('pessoas', 'pessoas_matricula_key', 'UNIQUE (empresa_id, matricula)'),
    ('parceiros', 'parceiros_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('parceiros', 'parceiros_nome_chk', 'CHECK (btrim(nome) <> '''')'),
    ('parceiros', 'parceiros_documento_key', 'UNIQUE (empresa_id, documento)'),
    ('parceiros', 'parceiros_tipos_chk', 'CHECK (cardinality(tipos) >= 1 AND tipos <@ ARRAY[''cliente'', ''fornecedor'', ''prestador'']::text[])'),
    ('centros_custo', 'centros_custo_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('centros_custo', 'centros_custo_empresa_id_id_key', 'UNIQUE (empresa_id, id)'),
    ('centros_custo', 'centros_custo_codigo_key', 'UNIQUE (empresa_id, codigo)'),
    ('centros_custo', 'centros_custo_pai_fkey', 'FOREIGN KEY (empresa_id, pai_id) REFERENCES public.centros_custo(empresa_id, id)'),
    ('centros_custo', 'centros_custo_pai_chk', 'CHECK (pai_id IS NULL OR pai_id <> id)'),
    ('unidades_medida', 'unidades_medida_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('unidades_medida', 'unidades_medida_sigla_key', 'UNIQUE (empresa_id, sigla)'),
    ('campos_extras', 'campos_extras_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.empresas(id) ON DELETE CASCADE'),
    ('campos_extras', 'campos_extras_chave_key', 'UNIQUE (empresa_id, entidade, chave)'),
    ('campos_extras', 'campos_extras_entidade_chk', 'CHECK (entidade IN (''pessoas'', ''parceiros'', ''centros_custo'', ''unidades_medida''))'),
    ('campos_extras', 'campos_extras_chave_chk', 'CHECK (chave ~ ''^[a-z][a-z0-9_]{0,39}$'')'),
    ('campos_extras', 'campos_extras_tipo_chk', 'CHECK (tipo IN (''texto'', ''numero'', ''data'', ''lista''))'),
    ('campos_extras', 'campos_extras_opcoes_chk', 'CHECK (jsonb_typeof(opcoes) = ''array'')'),
    ('perfis_usuarios', 'perfis_usuarios_pessoa_fkey', 'FOREIGN KEY (empresa_id, pessoa_id) REFERENCES public.pessoas(empresa_id, id)')
  ) AS v(tabela, nome, definicao) LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = r.nome AND conrelid = format('public.%I', r.tabela)::regclass
    ) THEN
      EXECUTE format('ALTER TABLE public.%I ADD CONSTRAINT %I %s', r.tabela, r.nome, r.definicao);
    END IF;
  END LOOP;
END $$;

CREATE INDEX IF NOT EXISTS parceiros_empresa_id_idx ON public.parceiros (empresa_id);
CREATE INDEX IF NOT EXISTS centros_custo_pai_id_idx ON public.centros_custo (pai_id);
CREATE INDEX IF NOT EXISTS perfis_usuarios_pessoa_id_idx ON public.perfis_usuarios (pessoa_id);

-- ---------------------------------------------------------------------------
-- 3. RLS: só a própria empresa; ver e editar por permissão. Sem DELETE.
-- ---------------------------------------------------------------------------
ALTER TABLE public.pessoas ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS pessoas_ver ON public.pessoas;
CREATE POLICY pessoas_ver ON public.pessoas
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.ver')));
DROP POLICY IF EXISTS pessoas_inserir ON public.pessoas;
CREATE POLICY pessoas_inserir ON public.pessoas
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP POLICY IF EXISTS pessoas_alterar ON public.pessoas;
CREATE POLICY pessoas_alterar ON public.pessoas
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP TRIGGER IF EXISTS pessoas_atualizado_em ON public.pessoas;
CREATE TRIGGER pessoas_atualizado_em BEFORE UPDATE ON public.pessoas
  FOR EACH ROW EXECUTE FUNCTION app.marcar_atualizado_em();
ALTER TABLE public.parceiros ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS parceiros_ver ON public.parceiros;
CREATE POLICY parceiros_ver ON public.parceiros
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.ver')));
DROP POLICY IF EXISTS parceiros_inserir ON public.parceiros;
CREATE POLICY parceiros_inserir ON public.parceiros
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP POLICY IF EXISTS parceiros_alterar ON public.parceiros;
CREATE POLICY parceiros_alterar ON public.parceiros
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP TRIGGER IF EXISTS parceiros_atualizado_em ON public.parceiros;
CREATE TRIGGER parceiros_atualizado_em BEFORE UPDATE ON public.parceiros
  FOR EACH ROW EXECUTE FUNCTION app.marcar_atualizado_em();
ALTER TABLE public.centros_custo ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS centros_custo_ver ON public.centros_custo;
CREATE POLICY centros_custo_ver ON public.centros_custo
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.ver')));
DROP POLICY IF EXISTS centros_custo_inserir ON public.centros_custo;
CREATE POLICY centros_custo_inserir ON public.centros_custo
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP POLICY IF EXISTS centros_custo_alterar ON public.centros_custo;
CREATE POLICY centros_custo_alterar ON public.centros_custo
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP TRIGGER IF EXISTS centros_custo_atualizado_em ON public.centros_custo;
CREATE TRIGGER centros_custo_atualizado_em BEFORE UPDATE ON public.centros_custo
  FOR EACH ROW EXECUTE FUNCTION app.marcar_atualizado_em();
ALTER TABLE public.unidades_medida ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS unidades_medida_ver ON public.unidades_medida;
CREATE POLICY unidades_medida_ver ON public.unidades_medida
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.ver')));
DROP POLICY IF EXISTS unidades_medida_inserir ON public.unidades_medida;
CREATE POLICY unidades_medida_inserir ON public.unidades_medida
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP POLICY IF EXISTS unidades_medida_alterar ON public.unidades_medida;
CREATE POLICY unidades_medida_alterar ON public.unidades_medida
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP TRIGGER IF EXISTS unidades_medida_atualizado_em ON public.unidades_medida;
CREATE TRIGGER unidades_medida_atualizado_em BEFORE UPDATE ON public.unidades_medida
  FOR EACH ROW EXECUTE FUNCTION app.marcar_atualizado_em();
ALTER TABLE public.campos_extras ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS campos_extras_ver ON public.campos_extras;
CREATE POLICY campos_extras_ver ON public.campos_extras
  AS PERMISSIVE FOR SELECT TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.ver')));
DROP POLICY IF EXISTS campos_extras_inserir ON public.campos_extras;
CREATE POLICY campos_extras_inserir ON public.campos_extras
  AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP POLICY IF EXISTS campos_extras_alterar ON public.campos_extras;
CREATE POLICY campos_extras_alterar ON public.campos_extras
  AS PERMISSIVE FOR UPDATE TO authenticated
  USING (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')))
  WITH CHECK (empresa_id = (SELECT app.empresa_atual()) AND (SELECT app.pode('nucleo.cadastros.editar')));
DROP TRIGGER IF EXISTS campos_extras_atualizado_em ON public.campos_extras;
CREATE TRIGGER campos_extras_atualizado_em BEFORE UPDATE ON public.campos_extras
  FOR EACH ROW EXECUTE FUNCTION app.marcar_atualizado_em();

REVOKE ALL ON TABLE public.pessoas, public.parceiros, public.centros_custo, public.unidades_medida, public.campos_extras FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.pessoas, public.parceiros, public.centros_custo, public.unidades_medida, public.campos_extras FROM authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.pessoas, public.parceiros, public.centros_custo, public.unidades_medida, public.campos_extras TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.pessoas, public.parceiros, public.centros_custo, public.unidades_medida, public.campos_extras TO service_role;
REVOKE ALL ON FUNCTION app.marcar_atualizado_em() FROM PUBLIC, anon;

-- ---------------------------------------------------------------------------
-- 4. Unidades comuns. app.semear_unidades(empresa) também é chamada no
--    provisionamento de empresa nova (skill provisionar-cliente). Aqui, só na
--    primeira aplicação (a empresa pode inativar ou renomear depois).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.semear_unidades(p_empresa uuid)
RETURNS void
LANGUAGE sql
SET search_path TO ''
AS $function$
  INSERT INTO public.unidades_medida (empresa_id, sigla, nome, grandeza)
  SELECT p_empresa, u.sigla, u.nome, u.grandeza
  FROM (VALUES
    ('un', 'Unidade', 'quantidade'),
    ('kg', 'Quilograma', 'massa'),
    ('L', 'Litro', 'volume'),
    ('h', 'Hora', 'tempo'),
    ('km', 'Quilômetro', 'distancia'),
    ('m', 'Metro', 'distancia')
  ) AS u(sigla, nome, grandeza)
  WHERE p_empresa IS NOT NULL
  ON CONFLICT (empresa_id, sigla) DO NOTHING
$function$;
REVOKE ALL ON FUNCTION app.semear_unidades(uuid) FROM PUBLIC, anon, authenticated;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0008_base_comum.sql') THEN
    PERFORM app.semear_unidades(e.id) FROM public.empresas e;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 5. meu_perfil com os dados regionais e o pessoa_id (texto da 0007 + campos).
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
  ('nucleo.cadastros.editar', 'nucleo', 'Criar, editar e inativar os cadastros comuns'),
  ('nucleo.cadastros.ver', 'nucleo', 'Ver os cadastros comuns (pessoas, parceiros, centros de custo, unidades)'),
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
-- Registro
-- ---------------------------------------------------------------------------
INSERT INTO public.migracoes_aplicadas (escopo, modulo_id, arquivo, checksum, aplicado_por)
VALUES ('plataforma', NULL, '0008_base_comum.sql', md5('0008_base_comum.sql'), current_user)
ON CONFLICT (escopo, arquivo) DO NOTHING;

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras'] LOOP
    IF has_table_privilege('anon', format('public.%I', t), 'SELECT, INSERT, UPDATE, DELETE')
       OR has_table_privilege('authenticated', format('public.%I', t), 'DELETE, TRUNCATE, REFERENCES, TRIGGER') THEN
      RAISE EXCEPTION 'privilégio indevido em public.%', t;
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = format('public.%I', t)::regclass) THEN
      RAISE EXCEPTION 'RLS desligado em public.%', t;
    END IF;
  END LOOP;
END $$;
