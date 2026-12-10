#!/bin/bash
# Sobe um banco Postgres vazio e testa todas as migrações de banco/migracoes/.
# Não fala com o Supabase: simula só o que o Supabase traz pronto
# (papéis anon/authenticated/service_role, auth.users, auth.uid() e um esboço
# do Storage: storage.buckets, storage.objects e storage.foldername).
#
# Passos:
#   1. aplica 0000 → última, em ordem. A partir da 0001, cada migração roda
#      numa transação só e é aplicada duas vezes seguidas (tem que ser
#      idempotente); o banco/docs/testes_NNNN.sql dela roda logo depois.
#      A partir da 0002, migração sem teste ou sem reversão é erro;
#   2. carrega a semente fictícia e roda de novo os testes de regressão
#      (todos, sem os trechos entre "-- pontual:inicio" e "-- pontual:fim",
#      que só valem logo depois da própria migração);
#   3. simula login (JWT, papel authenticated) e confere uma permissão
#      liberada, a idempotência da chamada, uma negada (VM403) e o anon barrado;
#   3b-3f. cenários de cada migração (empresas, módulos, operador);
#   4. reverte a última migração duas vezes, confere a reversão
#      (banco/docs/reverter_NNNN.sql), reaplica duas vezes e testa.
#
# Conexão:
#   - padrão: Postgres local via socket, como usuário postgres (sudo);
#   - CI: defina PGHOST/PGPORT/PGUSER (e PGPASSWORD) e o script usa psql direto.
# Só aceita servidor local e banco com nome terminado em "_teste", porque o
# banco é apagado e recriado.
set -euo pipefail
raiz="$(cd "$(dirname "$0")/.." && pwd)"
db="${PGDATABASE_TESTE:-plataforma_teste}"
export PGHOST="${PGHOST:-/var/run/postgresql}"
export PGPORT="${PGPORT:-5432}"
# Um serviço do libpq pode trazer um hostaddr remoto que o -h não sobrescreve.
unset PGSERVICE PGSERVICEFILE

# --- travas: só banco local e descartável ------------------------------------
case "$PGHOST" in
  /var/run/postgresql|/tmp|localhost|127.0.0.1|::1) ;;
  *)
    echo "PGHOST=$PGHOST não é local. Este script só roda em Postgres local." >&2
    exit 1
    ;;
esac
if [ -n "${PGHOSTADDR:-}" ] && [ "$PGHOSTADDR" != "127.0.0.1" ] && [ "$PGHOSTADDR" != "::1" ]; then
  echo "PGHOSTADDR=$PGHOSTADDR não é local." >&2
  exit 1
fi
if ! [[ "$db" =~ ^[a-z0-9_]+_teste$ ]]; then
  echo "PGDATABASE_TESTE=$db: o nome precisa terminar em _teste (só letras minúsculas, números e _)." >&2
  exit 1
fi

if [ -n "${PGUSER:-}" ] || [ "$(id -un)" = "postgres" ]; then
  psql_cmd=(psql -h "$PGHOST" -p "$PGPORT" -q)
else
  psql_cmd=(sudo -u postgres psql -h "$PGHOST" -p "$PGPORT" -q)
fi

# Um Supabase de verdade tem estes papéis; um Postgres de teste vazio, não.
papeis_supabase="$("${psql_cmd[@]}" -d postgres -tA -c "SELECT count(*) FROM pg_roles WHERE rolname IN ('supabase_admin', 'authenticator');")"
if [ "$papeis_supabase" != "0" ]; then
  echo "Este servidor tem papéis do Supabase. Recusado: só rode em Postgres de teste." >&2
  exit 1
fi

sql() { "${psql_cmd[@]}" -d "$db" -v ON_ERROR_STOP=1 "$@"; }
etapa() { printf '\n== %s\n' "$*"; }

mapfile -t migracoes < <(find "$raiz/banco/migracoes" -maxdepth 1 -name '[0-9][0-9][0-9][0-9]_*.sql' | sort)
if [ "${#migracoes[@]}" -eq 0 ]; then
  echo "nenhuma migração encontrada" >&2
  exit 1
fi

numero_de() { basename "$1" | cut -c1-4; }
teste_de() {
  local t="$raiz/banco/docs/testes_$(numero_de "$1").sql"
  if [ -f "$t" ]; then echo "$t"; fi
}
reversao_de() {
  local base
  base="$(basename "$1" .sql)"
  local r="$raiz/banco/migracoes/reverter/${base}_reverter.sql"
  if [ -f "$r" ]; then echo "$r"; fi
}
# Roda o teste sem os trechos pontuais (marcadores em linha própria).
teste_de_regressao() {
  sed -E '/^[[:space:]]*-- pontual:inicio[[:space:]]*$/,/^[[:space:]]*-- pontual:fim[[:space:]]*$/d' "$1" | sql -1
}
rodar_testes_de_regressao() {
  local m t
  for m in "${migracoes[@]}"; do
    t="$(teste_de "$m")"
    if [ -n "$t" ]; then
      echo "   teste $(basename "$t")"
      teste_de_regressao "$t"
    fi
  done
}

etapa "banco vazio: $db"
"${psql_cmd[@]}" -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS \"${db}\";"
"${psql_cmd[@]}" -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${db}\";"

sql <<'SQL'
CREATE SCHEMA IF NOT EXISTS extensions;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    CREATE ROLE service_role NOLOGIN NOINHERIT;
  END IF;
END $$;
-- No Supabase o postgres pode assumir esses papéis (SET ROLE).
GRANT anon, authenticated, service_role TO CURRENT_USER;
CREATE SCHEMA IF NOT EXISTS auth;
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
CREATE TABLE IF NOT EXISTS auth.users (
  id uuid PRIMARY KEY
);
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
  SELECT NULLIF(
    COALESCE(
      NULLIF(current_setting('request.jwt.claim.sub', true), ''),
      NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'
    ),
    ''
  )::uuid
$$;
-- Esboço do Storage do Supabase (só o que as migrações usam). Como no
-- Supabase, as tabelas são de outro papel e DELETE direto só passa com
-- storage.allow_delete_query = 'true'.
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'supabase_storage_admin') THEN
    CREATE ROLE supabase_storage_admin NOLOGIN;
  END IF;
END $$;
CREATE SCHEMA IF NOT EXISTS storage;
GRANT USAGE ON SCHEMA storage TO anon, authenticated, service_role;
CREATE TABLE IF NOT EXISTS storage.buckets (
  id text PRIMARY KEY,
  name text NOT NULL,
  public boolean DEFAULT false,
  file_size_limit bigint,
  allowed_mime_types text[]
);
CREATE TABLE IF NOT EXISTS storage.objects (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bucket_id text REFERENCES storage.buckets(id),
  name text NOT NULL,
  owner uuid DEFAULT auth.uid(),
  created_at timestamptz DEFAULT now()
);
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON storage.objects TO anon, authenticated;
GRANT SELECT ON storage.buckets TO authenticated;
CREATE OR REPLACE FUNCTION storage.foldername(name text)
RETURNS text[]
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
  _parts text[];
BEGIN
  SELECT string_to_array(name, '/') INTO _parts;
  RETURN _parts[1:array_length(_parts, 1) - 1];
END
$$;
GRANT EXECUTE ON FUNCTION storage.foldername(text) TO anon, authenticated, service_role;
CREATE OR REPLACE FUNCTION storage.protect_delete()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF coalesce(current_setting('storage.allow_delete_query', true), '') <> 'true' THEN
    RAISE EXCEPTION 'Direct deletion from storage tables is not allowed. Use the Storage API instead.';
  END IF;
  RETURN NULL;
END
$$;
DROP TRIGGER IF EXISTS protect_buckets_delete ON storage.buckets;
CREATE TRIGGER protect_buckets_delete BEFORE DELETE ON storage.buckets
  FOR EACH STATEMENT EXECUTE FUNCTION storage.protect_delete();
DROP TRIGGER IF EXISTS protect_objects_delete ON storage.objects;
CREATE TRIGGER protect_objects_delete BEFORE DELETE ON storage.objects
  FOR EACH STATEMENT EXECUTE FUNCTION storage.protect_delete();
GRANT SELECT, INSERT, UPDATE, DELETE ON storage.buckets, storage.objects TO CURRENT_USER;
GRANT USAGE ON SCHEMA storage TO supabase_storage_admin;
ALTER TABLE storage.buckets OWNER TO supabase_storage_admin;
ALTER TABLE storage.objects OWNER TO supabase_storage_admin;
SQL

etapa "1. migrações em ordem"
for m in "${migracoes[@]}"; do
  n="$(numero_de "$m")"
  if [ "$n" = "0000" ]; then
    # 0000 é o dump do esquema da produção: não é idempotente nem roda
    # numa transação só (cria extensões e tipos).
    echo "   aplica $(basename "$m")"
    sql -f "$m"
    continue
  fi
  echo "   aplica $(basename "$m")"
  sql -1 -f "$m"
  echo "   reaplica $(basename "$m") (idempotência)"
  sql -1 -f "$m"
  t="$(teste_de "$m")"
  if [ "$((10#$n))" -ge 2 ]; then
    if [ -z "$t" ]; then
      echo "$(basename "$m") não tem banco/docs/testes_${n}.sql" >&2
      exit 1
    fi
    if [ -z "$(reversao_de "$m")" ]; then
      echo "$(basename "$m") não tem reversão em banco/migracoes/reverter/" >&2
      exit 1
    fi
  fi
  if [ -n "$t" ]; then
    echo "   teste $(basename "$t")"
    sql -1 -f "$t"
  fi
done

etapa "2. semente fictícia e testes de regressão"
sql -1 -f "$raiz/banco/docs/seed_ficticia_local.sql"
rodar_testes_de_regressao

etapa "3. login simulado: mecânico abre OS, almoxarife recebe VM403, anon é barrado"
sql -1 <<'SQL'
SELECT set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE
  r1 jsonb;
  r2 jsonb;
BEGIN
  r1 := public.os_abrir_pelo_qr(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'VAZAMENTO FICTICIO', 'FRENTE 1', 12,
    'MECANICO FICTICIO', true, 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee');
  r2 := public.os_abrir_pelo_qr(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'VAZAMENTO FICTICIO', 'FRENTE 1', 12,
    'MECANICO FICTICIO', true, 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee');
  IF NOT coalesce((r1 ->> 'ok')::boolean, false) THEN
    RAISE EXCEPTION 'mecânico não abriu a OS: %', r1;
  END IF;
  IF NOT coalesce((r2 ->> 'repetido')::boolean, false) THEN
    RAISE EXCEPTION 'a segunda chamada com o mesmo id não voltou como repetida: %', r2;
  END IF;
END $$;
RESET ROLE;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.ordens_servico WHERE id = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee') <> 1 THEN
    RAISE EXCEPTION 'a OS do QR precisava existir uma vez só';
  END IF;
END $$;
SQL

sql -1 <<'SQL'
SELECT set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  PERFORM public.os_abrir_pelo_qr(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'NAO PODE', 'X', 12, 'ALMOX', false,
    'ffffffff-ffff-4fff-8fff-ffffffffffff');
  RAISE EXCEPTION 'almoxarife abriu OS; isso não pode';
EXCEPTION
  WHEN SQLSTATE 'VM403' THEN NULL;
END $$;
SQL

sql -1 <<'SQL'
SELECT set_config('request.jwt.claim.sub', '', true);
SET LOCAL ROLE anon;
DO $$
BEGIN
  PERFORM public.os_abrir_pelo_qr(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'ANON', 'X', 12, 'ANON', false,
    'abababab-abab-4bab-8bab-abababababab');
  RAISE EXCEPTION 'anon abriu OS; isso não pode';
EXCEPTION
  WHEN insufficient_privilege THEN NULL;
END $$;
SQL

# Cadastros do núcleo (0008): só a própria empresa, ver e editar por permissão.
if [ -n "$(sql -tA -c "SELECT to_regclass('public.pessoas')")" ]; then
etapa "3b. cadastros: outra empresa invisível, sem permissão não lê nem grava"
sql -1 <<'SQL'
INSERT INTO public.pessoas (id, empresa_id, nome)
VALUES ('a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1', '00000000-0000-4000-8000-0000000000aa', 'PESSOA DE OUTRA EMPRESA')
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.centros_custo (id, empresa_id, codigo, nome)
VALUES ('a2a2a2a2-a2a2-4a2a-8a2a-a2a2a2a2a2a2', '00000000-0000-4000-8000-0000000000aa', 'CC-OUTRA', 'CENTRO DE OUTRA EMPRESA')
ON CONFLICT (id) DO NOTHING;
-- Ligação entre empresas é recusada pela FK composta.
DO $$
BEGIN
  BEGIN
    INSERT INTO public.centros_custo (empresa_id, codigo, nome, pai_id)
    VALUES ('00000000-0000-0000-0000-000000000001', 'CC-INVASOR', 'X', 'a2a2a2a2-a2a2-4a2a-8a2a-a2a2a2a2a2a2');
    RAISE EXCEPTION 'centro de custo apontou para pai de outra empresa';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  BEGIN
    UPDATE public.perfis_usuarios SET pessoa_id = 'a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1'
    WHERE id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
    RAISE EXCEPTION 'perfil da empresa 1 apontou para pessoa de outra empresa';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  BEGIN
    UPDATE public.empresas SET fuso = 'Lua/Base' WHERE id = '00000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'fuso desconhecido foi aceito';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
END $$;
SQL
sql -1 <<'SQL'
SELECT set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  INSERT INTO public.pessoas (id, nome) VALUES ('b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2', 'PESSOA DA EMPRESA 1')
  ON CONFLICT (id) DO NOTHING;
  IF NOT EXISTS (SELECT 1 FROM public.pessoas WHERE id = 'b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2'
                 AND empresa_id = '00000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'admin não gravou pessoa na própria empresa';
  END IF;
  IF EXISTS (SELECT 1 FROM public.pessoas WHERE empresa_id <> '00000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'admin enxergou pessoa de outra empresa';
  END IF;
  IF (SELECT count(*) FROM public.unidades_medida) < 6 THEN
    RAISE EXCEPTION 'unidades comuns não vieram para a empresa 1';
  END IF;
  BEGIN
    INSERT INTO public.pessoas (nome, empresa_id) VALUES ('INVASOR', '00000000-0000-4000-8000-0000000000aa');
    RAISE EXCEPTION 'admin gravou pessoa em outra empresa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.pessoas SET empresa_id = '00000000-0000-4000-8000-0000000000aa'
    WHERE id = 'b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2';
    RAISE EXCEPTION 'admin moveu pessoa para outra empresa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.centros_custo WHERE empresa_id <> '00000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'admin enxergou centro de custo de outra empresa';
  END IF;
  BEGIN
    DELETE FROM public.pessoas WHERE id = 'b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2';
    RAISE EXCEPTION 'apagar pessoa pelo app precisava ser recusado';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SQL
sql -1 <<'SQL'
SELECT set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE
  t text;
  n integer;
BEGIN
  FOREACH t IN ARRAY ARRAY['pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras'] LOOP
    EXECUTE format('SELECT count(*) FROM public.%I', t) INTO n;
    IF n > 0 THEN RAISE EXCEPTION 'mecânico sem nucleo.cadastros.ver leu %', t; END IF;
  END LOOP;
  BEGIN
    INSERT INTO public.pessoas (nome) VALUES ('SEM PERMISSAO');
    RAISE EXCEPTION 'mecânico sem nucleo.cadastros.editar gravou pessoa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SQL
sql -1 <<'SQL'
SET LOCAL ROLE anon;
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras'] LOOP
    BEGIN
      EXECUTE format('SELECT 1 FROM public.%I LIMIT 1', t);
      RAISE EXCEPTION 'anon leu %', t;
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
  END LOOP;
END $$;
SQL
fi

# Login só com usuário e senha (0009): sem código, a pessoa é achada em
# qualquer empresa do banco, mas só se for única.
if [ "$(sql -tA -c "SELECT count(*) FROM public.migracoes_aplicadas WHERE arquivo = '0009_login_sem_codigo.sql'")" = "1" ]; then
etapa "3c. login sem código de empresa: acha a pessoa única; repetida entre empresas não entra"
sql <<'SQL'
BEGIN;
DO $$
BEGIN
  IF public.resolver_login('mec-fict', NULL) IS DISTINCT FROM 'mec-fict@vilasa.invalid' THEN
    RAISE EXCEPTION 'sem código, o mecânico fictício não foi achado';
  END IF;
  IF public.resolver_login('MEC-FICT', 'VILASA') IS DISTINCT FROM 'mec-fict@vilasa.invalid' THEN
    RAISE EXCEPTION 'com o código da empresa, o mecânico fictício não foi achado';
  END IF;
  IF public.resolver_login('mec-fict', 'OUTRA-VERSAO') IS NOT NULL THEN
    RAISE EXCEPTION 'com o código de outra empresa, achou o mecânico';
  END IF;
END $$;
INSERT INTO auth.users (id) VALUES ('44444444-4444-4444-8444-444444444444') ON CONFLICT (id) DO NOTHING;
INSERT INTO public.perfis_usuarios (id, matricula, nome, senha_acesso, cargos_lista, obras_permitidas, ativo, auth_user_id, email_login, empresa_id)
VALUES ('c4c4c4c4-c4c4-4c4c-8c4c-c4c4c4c4c4c4', 'MEC-FICT', 'Mecânico de Outra Empresa', 'ficticia-nao-e-senha',
        '["mecanico"]'::jsonb, '["TODAS"]'::jsonb, true, '44444444-4444-4444-8444-444444444444',
        'mec-fict@outra.login.invalid', '00000000-0000-4000-8000-0000000000aa');
DO $$
BEGIN
  IF public.resolver_login('mec-fict', NULL) IS NOT NULL THEN
    RAISE EXCEPTION 'matrícula repetida entre empresas entrou sem código';
  END IF;
  IF public.resolver_login('mec-fict', 'VILASA') IS DISTINCT FROM 'mec-fict@vilasa.invalid' THEN
    RAISE EXCEPTION 'com o código, a matrícula repetida não resolveu na empresa certa';
  END IF;
END $$;
-- Empresa inativa não conta: a repetição some e o código dela não resolve.
UPDATE public.empresas SET ativa = false WHERE id = '00000000-0000-4000-8000-0000000000aa';
SET LOCAL ROLE anon;
DO $$
BEGIN
  IF public.resolver_login('mec-fict', NULL) IS DISTINCT FROM 'mec-fict@vilasa.invalid' THEN
    RAISE EXCEPTION 'pessoa repetida só em empresa inativa bloqueou o login (anon)';
  END IF;
  IF public.resolver_login('mec-fict', 'OUTRA-VERSAO') IS NOT NULL THEN
    RAISE EXCEPTION 'código de empresa inativa resolveu login';
  END IF;
END $$;
RESET ROLE;
ROLLBACK;
SQL
fi

# Serviços do núcleo (0010): numeração, auditoria, notificações, calendário e
# anexos (Storage), cada um com o perfil certo. Tudo numa transação desfeita.
if [ "$(sql -tA -c "SELECT count(*) FROM public.migracoes_aplicadas WHERE arquivo = '0010_servicos_nucleo.sql'")" = "1" ]; then
etapa "3d. serviços do núcleo: numeração, auditoria, avisos, calendário e anexos por empresa e permissão"
sql <<'SQL'
\set ON_ERROR_STOP on
BEGIN;
-- Auditoria não entra na tabela de login (senha).
DO $$
BEGIN
  BEGIN
    PERFORM app.auditar_tabela('public.perfis_usuarios');
    RAISE EXCEPTION 'auditar_tabela aceitou perfis_usuarios';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'auditar_tabela aceitou%' THEN RAISE; END IF;
  END;
END $$;
-- Numeração: tabela de módulo de mentira, com o trigger genérico.
CREATE TABLE public.teste_numerados (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL,
  numero bigint,
  senha text
);
SELECT app.auditar_tabela('public.teste_numerados');
CREATE TRIGGER teste_numerar BEFORE INSERT ON public.teste_numerados
  FOR EACH ROW EXECUTE FUNCTION app.numerar('teste.pedido', 'numero');
DO $$
DECLARE
  v_e1 uuid := '00000000-0000-0000-0000-000000000001';
  v_aa uuid := '00000000-0000-4000-8000-0000000000aa';
BEGIN
  INSERT INTO public.teste_numerados (empresa_id) VALUES (v_e1), (v_e1), (v_aa), (v_e1);
  IF (SELECT array_agg(numero ORDER BY numero) FROM public.teste_numerados WHERE empresa_id = v_e1) <> ARRAY[1, 2, 3]::bigint[]
     OR (SELECT numero FROM public.teste_numerados WHERE empresa_id = v_aa) <> 1 THEN
    RAISE EXCEPTION 'numeração fora de sequência ou misturada entre empresas';
  END IF;
  BEGIN
    INSERT INTO public.teste_numerados (empresa_id) VALUES (v_e1);
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'P0099';
  EXCEPTION WHEN SQLSTATE 'P0099' THEN NULL;
  END;
  INSERT INTO public.teste_numerados (empresa_id, numero) VALUES (v_e1, 99);
  INSERT INTO public.teste_numerados (empresa_id) VALUES (v_e1);
  IF NOT EXISTS (SELECT 1 FROM public.teste_numerados WHERE empresa_id = v_e1 AND numero = 4)
     OR NOT EXISTS (SELECT 1 FROM public.teste_numerados WHERE numero = 99) THEN
    RAISE EXCEPTION 'número desfeito deixou buraco, ou número informado foi trocado';
  END IF;
  INSERT INTO public.teste_numerados (empresa_id, senha) VALUES (v_e1, 'segredo');
  UPDATE public.teste_numerados SET senha = 'outro' WHERE senha = 'segredo';
  IF NOT EXISTS (SELECT 1 FROM public.auditoria WHERE tabela = 'teste_numerados')
     OR EXISTS (SELECT 1 FROM public.auditoria WHERE tabela = 'teste_numerados'
                AND (antes ? 'senha' OR depois ? 'senha')) THEN
    RAISE EXCEPTION 'auditoria gravou a coluna senha (ou não gravou nada)';
  END IF;
  BEGIN
    PERFORM app.proximo_numero(v_e1, 'SEM_PREFIXO');
    RAISE EXCEPTION 'série sem prefixo de módulo foi aceita';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END $$;

-- Dados de outra empresa e avisos de teste.
INSERT INTO public.notificacoes (id, empresa_id, modulo_id, para_cargo, titulo)
VALUES ('e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1', '00000000-0000-4000-8000-0000000000aa', 'nucleo', 'admin', 'AVISO DE OUTRA EMPRESA'),
       ('e2e2e2e2-e2e2-4e2e-8e2e-e2e2e2e2e2e2', '00000000-0000-0000-0000-000000000001', 'nucleo', 'almoxarife', 'AVISO AO ALMOXARIFE');
INSERT INTO public.notificacoes (id, empresa_id, modulo_id, para_perfil, titulo)
VALUES ('e3e3e3e3-e3e3-4e3e-8e3e-e3e3e3e3e3e3', '00000000-0000-0000-0000-000000000001', 'nucleo',
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'AVISO AO MECANICO');
INSERT INTO storage.objects (bucket_id, name)
VALUES ('anexos', '00000000-0000-4000-8000-0000000000aa/nucleo/pessoas/x/outra.png');
INSERT INTO public.pessoas (id, empresa_id, nome)
VALUES ('a3a3a3a3-a3a3-4a3a-8a3a-a3a3a3a3a3a3', '00000000-0000-4000-8000-0000000000aa', 'AUDITADA DE OUTRA EMPRESA');
INSERT INTO public.locais (id, empresa_id, codigo, nome, caminho, ativo)
VALUES ('a4a4a4a4-a4a4-4a4a-8a4a-a4a4a4a4a4a4', '00000000-0000-4000-8000-0000000000aa', 'L-OUTRA', 'LOCAL DE OUTRA EMPRESA',
        'L-OUTRA', true);
-- Linhas de anexo gravadas pelo dono do banco: outra empresa, diesel e frota.
INSERT INTO public.anexos (id, empresa_id, modulo_id, tabela, registro_id, caminho, nome, tipo_mime, tamanho, criado_por)
VALUES ('e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5', '00000000-0000-4000-8000-0000000000aa', 'nucleo', 'pessoas', 'x',
        '00000000-0000-4000-8000-0000000000aa/nucleo/pessoas/x/outra.png', 'outra.png', 'image/png', 10, NULL),
       ('e6e6e6e6-e6e6-4e6e-8e6e-e6e6e6e6e6e6', '00000000-0000-0000-0000-000000000001', 'diesel', 'diesel_tanques', 't1',
        '00000000-0000-0000-0000-000000000001/diesel/diesel_tanques/t1/nota.pdf', 'nota.pdf', 'application/pdf', 10, NULL),
       ('e7e7e7e7-e7e7-4e7e-8e7e-e7e7e7e7e7e7', '00000000-0000-0000-0000-000000000001', 'frota', 'equipamentos', 'q1',
        '00000000-0000-0000-0000-000000000001/frota/equipamentos/q1/placa.jpg', 'placa.jpg', 'image/jpeg', 10, NULL);
INSERT INTO storage.objects (bucket_id, name)
VALUES ('anexos', '00000000-0000-0000-0000-000000000001/frota/equipamentos/q1/placa.jpg');

-- Admin da empresa 1.
SELECT set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE
  v_e1 uuid := '00000000-0000-0000-0000-000000000001';
  v_pessoa uuid;
  v_n integer;
  v_id uuid;
BEGIN
  -- Auditoria: grava quem, o antes e o depois; outra empresa invisível.
  INSERT INTO public.pessoas (nome) VALUES ('AUDITADA') RETURNING id INTO v_pessoa;
  UPDATE public.pessoas SET nome = 'AUDITADA 2' WHERE id = v_pessoa;
  IF NOT EXISTS (
    SELECT 1 FROM public.auditoria
    WHERE tabela = 'pessoas' AND registro_id = v_pessoa::text AND acao = 'UPDATE'
      AND antes ->> 'nome' = 'AUDITADA' AND depois ->> 'nome' = 'AUDITADA 2'
      AND auth_user_id = '33333333-3333-4333-8333-333333333333'
  ) THEN
    RAISE EXCEPTION 'auditoria não gravou o antes, o depois e quem mudou';
  END IF;
  SELECT count(*) INTO v_n FROM public.auditoria WHERE registro_id = v_pessoa::text;
  UPDATE public.pessoas SET nome = nome WHERE id = v_pessoa;
  IF (SELECT count(*) FROM public.auditoria WHERE registro_id = v_pessoa::text) <> v_n THEN
    RAISE EXCEPTION 'update sem mudança gerou registro de auditoria';
  END IF;
  IF EXISTS (SELECT 1 FROM public.auditoria WHERE empresa_id <> v_e1) THEN
    RAISE EXCEPTION 'admin leu auditoria de outra empresa';
  END IF;
  BEGIN
    INSERT INTO public.auditoria (empresa_id, tabela, acao) VALUES (v_e1, 'x', 'INSERT');
    RAISE EXCEPTION 'app gravou direto na auditoria';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  -- Avisos: admin não vê o da outra empresa nem o de outro cargo/perfil.
  IF EXISTS (SELECT 1 FROM public.notificacoes) THEN
    RAISE EXCEPTION 'admin leu aviso que não é dele';
  END IF;
  v_id := public.notificar('nucleo', 'Conferir estoque', 'texto', NULL, ' Almoxarife ');
  IF v_id IS NULL THEN RAISE EXCEPTION 'notificar não devolveu o id'; END IF;
  BEGIN
    PERFORM public.notificar('modulo_que_nao_existe', 'x');
    RAISE EXCEPTION 'aviso de módulo desligado foi aceito';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM public.notificar('nucleo', 'x', NULL, NULL, NULL);
    RAISE EXCEPTION 'aviso sem destino foi aceito';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  PERFORM public.notificar('nucleo', 'Com link', NULL, NULL, 'admin', '{"tela": "cadastros", "id": "x"}'::jsonb);
  BEGIN
    PERFORM public.notificar('nucleo', 'x', NULL, NULL, 'admin', '{"url": "https://exemplo.invalid"}'::jsonb);
    RAISE EXCEPTION 'aviso com link fora do formato foi aceito';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.notificacoes (modulo_id, para_cargo, titulo) VALUES ('nucleo', 'admin', 'direto');
    RAISE EXCEPTION 'app gravou aviso direto, sem notificar';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  -- Calendário.
  INSERT INTO public.feriados (data, nome) VALUES ('2026-12-25', 'Natal');
  INSERT INTO public.turnos (nome, inicio, fim) VALUES ('Comercial', '07:00', '17:00');
  IF public.dia_util('2026-12-25') OR NOT public.dia_util('2026-12-24')
     OR public.dia_util('2026-12-26') OR public.dia_util('2026-12-27') THEN
    RAISE EXCEPTION 'dia_util errou feriado ou fim de semana';
  END IF;
  BEGIN
    INSERT INTO public.turnos (nome, dias, inicio, fim) VALUES ('Errado', ARRAY[7]::smallint[], '07:00', '17:00');
    RAISE EXCEPTION 'turno com dia 7 foi aceito';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.feriados (data, nome, empresa_id) VALUES ('2026-12-31', 'X', '00000000-0000-4000-8000-0000000000aa');
    RAISE EXCEPTION 'admin gravou feriado em outra empresa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.feriados (data, nome, local_id) VALUES ('2026-12-31', 'X', 'a4a4a4a4-a4a4-4a4a-8a4a-a4a4a4a4a4a4');
    RAISE EXCEPTION 'admin gravou feriado em local de outra empresa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public.auditoria WHERE tabela = 'feriados') THEN
    RAISE EXCEPTION 'feriado não foi auditado';
  END IF;

  -- Anexos: arquivo e linha na própria empresa; outra empresa barrada.
  INSERT INTO storage.objects (bucket_id, name)
  VALUES ('anexos', v_e1 || '/nucleo/pessoas/' || v_pessoa || '/foto.png');
  IF (SELECT count(*) FROM storage.objects) <> 2
     OR EXISTS (SELECT 1 FROM storage.objects WHERE name NOT LIKE v_e1 || '/%') THEN
    RAISE EXCEPTION 'admin não viu só os arquivos da própria empresa';
  END IF;
  IF EXISTS (SELECT 1 FROM public.anexos WHERE empresa_id <> v_e1) THEN
    RAISE EXCEPTION 'admin viu linha de anexo de outra empresa';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.anexos WHERE modulo_id = 'diesel') THEN
    RAISE EXCEPTION 'admin não viu o anexo do diesel ligado';
  END IF;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name)
    VALUES ('anexos', '00000000-0000-4000-8000-0000000000aa/nucleo/pessoas/x/invasor.png');
    RAISE EXCEPTION 'admin enviou arquivo para outra empresa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  INSERT INTO public.anexos (id, modulo_id, tabela, registro_id, caminho, nome, tipo_mime, tamanho)
  VALUES ('e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4', 'nucleo', 'pessoas', v_pessoa::text,
          v_e1 || '/nucleo/pessoas/' || v_pessoa || '/foto.png', 'foto.png', 'image/png', 1000);
  BEGIN
    INSERT INTO public.anexos (modulo_id, tabela, registro_id, caminho, nome, tipo_mime, tamanho)
    VALUES ('nucleo', 'pessoas', v_pessoa::text, v_e1 || '/nucleo/pessoas/' || v_pessoa || '/grande.pdf',
            'grande.pdf', 'application/pdf', 20000000);
    RAISE EXCEPTION 'anexo de 20 MB foi aceito';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public.anexos (modulo_id, tabela, registro_id, caminho, nome, tipo_mime, tamanho)
    VALUES ('nucleo', 'pessoas', v_pessoa::text, v_e1 || '/frota/pessoas/' || v_pessoa || '/x.png', 'x.png', 'image/png', 10);
    RAISE EXCEPTION 'anexo com caminho de outro módulo foi aceito';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    UPDATE public.anexos SET nome = 'trocado.png' WHERE id = 'e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4';
    RAISE EXCEPTION 'anexo enviado teve o nome trocado';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  UPDATE public.anexos SET ativo = false WHERE id = 'e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4';
  IF (SELECT ativo FROM public.anexos WHERE id = 'e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4') THEN
    RAISE EXCEPTION 'anexo não foi inativado';
  END IF;
  BEGIN
    DELETE FROM public.anexos WHERE id = 'e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4';
    RAISE EXCEPTION 'app apagou anexo';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

-- Módulo desligado: arquivo do módulo some e não entra.
INSERT INTO storage.objects (bucket_id, name)
VALUES ('anexos', '00000000-0000-0000-0000-000000000001/diesel/diesel_tanques/t1/nota.pdf');
UPDATE public.empresa_modulos SET ativo = false
WHERE empresa_id = '00000000-0000-0000-0000-000000000001' AND modulo_id = 'diesel';
SELECT set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM storage.objects WHERE name LIKE '%/diesel/%') THEN
    RAISE EXCEPTION 'arquivo de módulo desligado ficou visível';
  END IF;
  IF EXISTS (SELECT 1 FROM public.anexos WHERE modulo_id = 'diesel') THEN
    RAISE EXCEPTION 'linha de anexo de módulo desligado ficou visível';
  END IF;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name)
    VALUES ('anexos', '00000000-0000-0000-0000-000000000001/diesel/diesel_tanques/t1/outra.pdf');
    RAISE EXCEPTION 'arquivo entrou em módulo desligado';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

-- Almoxarife: vê os avisos do cargo, marca como lido, não lê auditoria.
SELECT set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.notificacoes) <> 2
     OR EXISTS (SELECT 1 FROM public.notificacoes WHERE para_cargo IS DISTINCT FROM 'almoxarife') THEN
    RAISE EXCEPTION 'almoxarife não viu exatamente os 2 avisos do cargo';
  END IF;
  INSERT INTO public.notificacoes_lidas (notificacao_id) VALUES ('e2e2e2e2-e2e2-4e2e-8e2e-e2e2e2e2e2e2');
  IF (SELECT count(*) FROM public.notificacoes_lidas) <> 1 THEN
    RAISE EXCEPTION 'marcar como lido não gravou';
  END IF;
  BEGIN
    INSERT INTO public.notificacoes_lidas (notificacao_id) VALUES ('e3e3e3e3-e3e3-4e3e-8e3e-e3e3e3e3e3e3');
    RAISE EXCEPTION 'almoxarife marcou aviso de outro';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.notificacoes_lidas (notificacao_id, perfil_id)
    VALUES ('e2e2e2e2-e2e2-4e2e-8e2e-e2e2e2e2e2e2', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc');
    RAISE EXCEPTION 'almoxarife marcou como lido em nome de outro';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.auditoria) THEN
    RAISE EXCEPTION 'almoxarife leu auditoria sem nucleo.auditoria.ver';
  END IF;
  BEGIN
    PERFORM public.notificar('nucleo', 'x', NULL, NULL, 'admin');
    RAISE EXCEPTION 'almoxarife enviou aviso sem nucleo.notificacoes.enviar';
  EXCEPTION WHEN SQLSTATE 'VM403' THEN NULL;
  END;
END $$;
RESET ROLE;

-- Mecânico: vê o aviso dele, lê feriado (dia útil) sem nucleo.cadastros.ver,
-- envia anexo, não grava feriado.
SELECT set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.notificacoes) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.notificacoes WHERE id = 'e3e3e3e3-e3e3-4e3e-8e3e-e3e3e3e3e3e3') THEN
    RAISE EXCEPTION 'mecânico não viu só o aviso dele';
  END IF;
  IF public.dia_util('2026-12-25') THEN
    RAISE EXCEPTION 'mecânico não enxergou o feriado no dia_util';
  END IF;
  INSERT INTO storage.objects (bucket_id, name)
  VALUES ('anexos', '00000000-0000-0000-0000-000000000001/os/ordens_servico/123/foto.jpg');
  -- Sem frota.ver: o anexo da frota não aparece e não entra.
  IF EXISTS (SELECT 1 FROM storage.objects WHERE name LIKE '%/frota/%')
     OR EXISTS (SELECT 1 FROM public.anexos WHERE modulo_id = 'frota') THEN
    RAISE EXCEPTION 'mecânico sem frota.ver viu anexo da frota';
  END IF;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name)
    VALUES ('anexos', '00000000-0000-0000-0000-000000000001/frota/equipamentos/q1/outra.jpg');
    RAISE EXCEPTION 'mecânico sem frota.ver enviou arquivo da frota';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.anexos (modulo_id, tabela, registro_id, caminho, nome, tipo_mime, tamanho)
    VALUES ('frota', 'equipamentos', 'q1', '00000000-0000-0000-0000-000000000001/frota/equipamentos/q1/outra.jpg',
            'outra.jpg', 'image/jpeg', 10);
    RAISE EXCEPTION 'mecânico sem frota.ver registrou anexo da frota';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.feriados (data, nome) VALUES ('2026-11-02', 'Finados');
    RAISE EXCEPTION 'mecânico sem nucleo.cadastros.editar gravou feriado';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.numeracoes) THEN
    RAISE EXCEPTION 'mecânico sem nucleo.cadastros.ver leu a numeração';
  END IF;
END $$;
RESET ROLE;

-- Cargo sem nucleo.anexos.*: tira os pares do almoxarife (desfeito no fim).
DELETE FROM public.cargo_permissoes
WHERE empresa_id = '00000000-0000-0000-0000-000000000001' AND cargo_codigo = 'almoxarife'
  AND permissao_id LIKE 'nucleo.anexos.%';
SELECT set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE
  v_n integer;
BEGIN
  IF EXISTS (SELECT 1 FROM storage.objects) OR EXISTS (SELECT 1 FROM public.anexos) THEN
    RAISE EXCEPTION 'cargo sem nucleo.anexos.ver leu anexo';
  END IF;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name)
    VALUES ('anexos', '00000000-0000-0000-0000-000000000001/estoque/pecas_estoque/p1/nf.pdf');
    RAISE EXCEPTION 'cargo sem nucleo.anexos.enviar enviou arquivo';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.anexos (modulo_id, tabela, registro_id, caminho, nome, tipo_mime, tamanho)
    VALUES ('estoque', 'pecas_estoque', 'p1', '00000000-0000-0000-0000-000000000001/estoque/pecas_estoque/p1/nf.pdf',
            'nf.pdf', 'application/pdf', 10);
    RAISE EXCEPTION 'cargo sem nucleo.anexos.enviar registrou anexo';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  UPDATE public.anexos SET ativo = false WHERE id = 'e7e7e7e7-e7e7-4e7e-8e7e-e7e7e7e7e7e7';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'cargo sem nucleo.anexos.enviar inativou anexo';
  END IF;
END $$;
RESET ROLE;

SET LOCAL ROLE anon;
DO $$
BEGIN
  BEGIN
    PERFORM 1 FROM public.notificacoes LIMIT 1;
    RAISE EXCEPTION 'anon leu avisos';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM public.dia_util('2026-12-25');
    RAISE EXCEPTION 'anon chamou dia_util';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM storage.objects) THEN
    RAISE EXCEPTION 'anon viu arquivo de anexo';
  END IF;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name)
    VALUES ('anexos', '00000000-0000-0000-0000-000000000001/nucleo/pessoas/x/anon.png');
    RAISE EXCEPTION 'anon enviou arquivo de anexo';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM app.perfil_atual();
    RAISE EXCEPTION 'anon chamou app.perfil_atual';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM app.pode_anexo('nucleo', 'ver');
    RAISE EXCEPTION 'anon chamou app.pode_anexo';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
ROLLBACK;
SQL
fi

# Isolamento no banco (0011): cada perfil só enxerga e grava a própria
# empresa, tabela de módulo desligado some e o portal QR respeita a Frota.
# Tudo numa transação desfeita no fim.
if [ -n "$(sql -tA -c "SELECT to_regprocedure('app.modulo_ativo_na(uuid, text)')")" ]; then
etapa "3e. isolamento: outra empresa invisível, módulo desligado some, portal QR respeita a Frota"
sql <<'SQL'
\set ON_ERROR_STOP 1
BEGIN;
-- Desliga um módulo e, antes, os que dependem dele (como o dono da plataforma).
CREATE FUNCTION pg_temp.desligar(p_empresa uuid, p_modulo text) RETURNS void
LANGUAGE plpgsql AS $f$
DECLARE d text;
BEGIN
  FOR d IN
    SELECT em.modulo_id FROM public.empresa_modulos em JOIN public.modulos m ON m.id = em.modulo_id
    WHERE em.empresa_id = p_empresa AND em.ativo AND p_modulo = ANY (coalesce(m.depende, ARRAY[]::text[]))
  LOOP
    PERFORM pg_temp.desligar(p_empresa, d);
  END LOOP;
  UPDATE public.empresa_modulos SET ativo = false WHERE empresa_id = p_empresa AND modulo_id = p_modulo AND ativo;
END $f$;

-- Dados da outra empresa e um pcm na empresa 1.
INSERT INTO auth.users (id) VALUES ('44444444-4444-4444-8444-444444444444') ON CONFLICT (id) DO NOTHING;
INSERT INTO public.perfis_usuarios (id, matricula, nome, senha_acesso, cargos_lista, obras_permitidas, ativo, auth_user_id, empresa_id)
VALUES
  ('e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4', 'PCM-FICT', 'PCM FICTICIO', 'ficticia-nao-e-senha', '["pcm"]', '["TODAS"]', true,
   '44444444-4444-4444-8444-444444444444', '00000000-0000-0000-0000-000000000001'),
  ('e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5', 'OUTRA-FICT', 'PERFIL DE OUTRA EMPRESA', 'ficticia-nao-e-senha', '["admin"]', '["TODAS"]', true,
   NULL, '00000000-0000-4000-8000-0000000000aa');
INSERT INTO public.equipamentos (id, tag, nome, unidade_medida, horimetro_atual, empresa_id, situacao_ciclo)
VALUES ('e6e6e6e6-e6e6-4e6e-8e6e-e6e6e6e6e6e6', 'QR-OUTRA', 'MAQUINA DE OUTRA EMPRESA', 'H', 5,
        '00000000-0000-4000-8000-0000000000aa', 'ativo');
INSERT INTO public.ordens_servico (id, equipamento_id, descricao_problema, empresa_id)
VALUES ('e7e7e7e7-e7e7-4e7e-8e7e-e7e7e7e7e7e7', 'e6e6e6e6-e6e6-4e6e-8e6e-e6e6e6e6e6e6', 'OS DE OUTRA EMPRESA',
        '00000000-0000-4000-8000-0000000000aa');
INSERT INTO public.diario_horimetro (id, equipamento_id, leitura, empresa_id)
VALUES ('e8e8e8e8-e8e8-4e8e-8e8e-e8e8e8e8e8e8', 'e6e6e6e6-e6e6-4e6e-8e6e-e6e6e6e6e6e6', 6,
        '00000000-0000-4000-8000-0000000000aa');
INSERT INTO public.pecas_estoque (id, descricao, empresa_id)
VALUES ('e9e9e9e9-e9e9-4e9e-8e9e-e9e9e9e9e9e9', 'PECA DE OUTRA EMPRESA', '00000000-0000-4000-8000-0000000000aa');

-- Admin da empresa 1: não lê, não altera nem grava na outra empresa.
SELECT set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE v_n integer;
BEGIN
  IF EXISTS (SELECT 1 FROM public.ordens_servico WHERE empresa_id <> app.empresa_atual())
     OR EXISTS (SELECT 1 FROM public.diario_horimetro WHERE empresa_id <> app.empresa_atual())
     OR EXISTS (SELECT 1 FROM public.pecas_estoque WHERE empresa_id <> app.empresa_atual())
     OR EXISTS (SELECT 1 FROM public.equipamentos WHERE empresa_id <> app.empresa_atual())
     -- perfis_usuarios só libera algumas colunas ao app (sem empresa_id).
     OR EXISTS (SELECT 1 FROM public.perfis_usuarios WHERE id = 'e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5') THEN
    RAISE EXCEPTION 'admin da empresa 1 leu dado da outra empresa';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.perfis_usuarios) OR NOT EXISTS (SELECT 1 FROM public.equipamentos) THEN
    RAISE EXCEPTION 'admin deixou de ler a própria empresa';
  END IF;
  UPDATE public.ordens_servico SET descricao_problema = 'INVADIDA' WHERE id = 'e7e7e7e7-e7e7-4e7e-8e7e-e7e7e7e7e7e7';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 0 THEN RAISE EXCEPTION 'admin alterou OS de outra empresa'; END IF;
  BEGIN
    INSERT INTO public.pecas_estoque (descricao, empresa_id) VALUES ('INVASORA', '00000000-0000-4000-8000-0000000000aa');
    RAISE EXCEPTION 'admin gravou peça na outra empresa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.pecas_estoque SET empresa_id = '00000000-0000-4000-8000-0000000000aa'
    WHERE empresa_id = app.empresa_atual();
    INSERT INTO public.pecas_estoque (descricao) VALUES ('PECA PROPRIA');
    UPDATE public.pecas_estoque SET empresa_id = '00000000-0000-4000-8000-0000000000aa' WHERE descricao = 'PECA PROPRIA';
    RAISE EXCEPTION 'admin mudou peça de empresa';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

-- Mecânico continua lendo a OS da empresa dele.
SELECT set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.ordens_servico WHERE id = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee') THEN
    RAISE EXCEPTION 'mecânico deixou de ler a OS da própria empresa';
  END IF;
  BEGIN
    INSERT INTO public.diesel_tanques (codigo) VALUES ('MEC-NAO');
    RAISE EXCEPTION 'mecânico gravou diesel sem diesel.gerenciar';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

-- PCM grava diesel (diesel.gerenciar, antes pelo nome do cargo).
SELECT set_config('request.jwt.claim.sub', '44444444-4444-4444-8444-444444444444', true);
SET LOCAL ROLE authenticated;
INSERT INTO public.diesel_tanques (id, codigo) VALUES ('eaeaeaea-eaea-4eae-8eae-eaeaeaeaeaea', 'TQ-FICT');
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.diesel_tanques WHERE id = 'eaeaeaea-eaea-4eae-8eae-eaeaeaeaeaea') THEN
    RAISE EXCEPTION 'pcm não leu o tanque que gravou';
  END IF;
END $$;
RESET ROLE;

-- Diesel desligado: some e não grava. Religado: volta.
SELECT pg_temp.desligar('00000000-0000-0000-0000-000000000001', 'diesel');
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.diesel_tanques) THEN
    RAISE EXCEPTION 'tanque apareceu com o diesel desligado';
  END IF;
  BEGIN
    INSERT INTO public.diesel_tanques (codigo) VALUES ('TQ-DESLIGADO');
    RAISE EXCEPTION 'pcm gravou diesel com o módulo desligado';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
UPDATE public.empresa_modulos SET ativo = true
WHERE empresa_id = '00000000-0000-0000-0000-000000000001' AND modulo_id = 'diesel';
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.diesel_tanques WHERE id = 'eaeaeaea-eaea-4eae-8eae-eaeaeaeaeaea') THEN
    RAISE EXCEPTION 'tanque não voltou com o diesel religado';
  END IF;
END $$;
RESET ROLE;

-- Portal QR (anon): lança com a Frota ligada; com a Frota desligada, recusa.
-- Última leitura antiga, para o limite de salto não atrapalhar.
UPDATE public.equipamentos SET horimetro_atual = 10, horimetro_atualizado_em = now() - interval '10 days'
WHERE id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
SELECT set_config('request.jwt.claim.sub', '', true);
SET LOCAL ROLE anon;
DO $$
DECLARE r jsonb;
BEGIN
  r := public.lancar_horimetro('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 15, 'OPERADOR FICTICIO');
  IF NOT coalesce((r ->> 'ok')::boolean, false) THEN
    RAISE EXCEPTION 'leitura com a Frota ligada não entrou: %', r;
  END IF;
END $$;
RESET ROLE;
SELECT pg_temp.desligar('00000000-0000-0000-0000-000000000001', 'frota');
SET LOCAL ROLE anon;
DO $$
BEGIN
  PERFORM public.lancar_horimetro('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 16, 'OPERADOR FICTICIO');
  RAISE EXCEPTION 'leitura entrou com a Frota desligada';
EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF SQLERRM NOT LIKE 'MODULO_DESLIGADO%' THEN RAISE; END IF;
END $$;
RESET ROLE;
-- Com a Frota desligada, o horímetro também some para quem está logado.
SELECT set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.diario_horimetro) THEN
    RAISE EXCEPTION 'leitura apareceu com a Frota desligada';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.equipamentos) THEN
    RAISE EXCEPTION 'ativo (núcleo) sumiu junto com a Frota';
  END IF;
END $$;
RESET ROLE;
ROLLBACK;
SQL
fi

# Ciclo de vida dos módulos (0012): só o operador da plataforma liga e
# desliga, com dependência conferida na hora e histórico; o admin da empresa
# é recusado; meu_perfil traz a versão do banco; assinatura adulterada para a
# migração. Tudo numa transação desfeita.
if [ -n "$(sql -tA -c "SELECT to_regprocedure('public.plataforma_definir_modulo(text, boolean, jsonb)')")" ]; then
etapa "3f. ciclo dos módulos: operador liga e desliga, admin da empresa recusado, versão no perfil, assinatura adulterada"
sql <<'SQL'
\set ON_ERROR_STOP 1
BEGIN;
-- Operador fictício, com perfil na empresa 1 (cargo sem permissão nenhuma).
INSERT INTO auth.users (id) VALUES ('55555555-5555-4555-8555-555555555555') ON CONFLICT (id) DO NOTHING;
INSERT INTO public.perfis_usuarios (id, matricula, nome, senha_acesso, cargos_lista, obras_permitidas, ativo, auth_user_id, empresa_id)
VALUES ('f5f5f5f5-f5f5-4f5f-8f5f-f5f5f5f5f5f5', 'OPER-FICT', 'OPERADOR FICTICIO', 'ficticia-nao-e-senha', '["encarregado"]', '[]', true,
        '55555555-5555-4555-8555-555555555555', '00000000-0000-0000-0000-000000000001');
INSERT INTO public.plataforma_usuarios (auth_user_id, papel) VALUES ('55555555-5555-4555-8555-555555555555', 'operador');

-- Admin da empresa: não lista, não liga, não desliga, não grava direto.
SELECT set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE p jsonb;
BEGIN
  p := public.meu_perfil();
  IF (p ->> 'operador_plataforma')::boolean IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'admin da empresa saiu como operador: %', p ->> 'operador_plataforma';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p -> 'modulos') m
                 WHERE m ->> 'id' = 'diesel' AND m ->> 'versao_banco' ~ '^\d+\.\d+\.\d+$') THEN
    RAISE EXCEPTION 'meu_perfil sem versao_banco: %', p -> 'modulos';
  END IF;
  BEGIN
    PERFORM public.plataforma_modulos();
    RAISE EXCEPTION 'admin da empresa listou o ciclo dos módulos';
  EXCEPTION WHEN SQLSTATE 'VM403' THEN NULL;
  END;
  BEGIN
    PERFORM public.plataforma_definir_modulo('diesel', false);
    RAISE EXCEPTION 'admin da empresa desligou módulo';
  EXCEPTION WHEN SQLSTATE 'VM403' THEN NULL;
  END;
  BEGIN
    UPDATE public.empresa_modulos SET ativo = false WHERE modulo_id = 'diesel';
    RAISE EXCEPTION 'admin da empresa gravou direto em empresa_modulos';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

-- Operador: lista, desliga, recusa dependência e obrigatório, religa, ajusta config.
SELECT set_config('request.jwt.claim.sub', '55555555-5555-4555-8555-555555555555', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE p jsonb; r jsonb;
BEGIN
  p := public.meu_perfil();
  IF NOT (p ->> 'operador_plataforma')::boolean THEN
    RAISE EXCEPTION 'operador não saiu como operador';
  END IF;
  r := public.plataforma_modulos();
  IF jsonb_array_length(r -> 'modulos') < 8 THEN
    RAISE EXCEPTION 'plataforma_modulos não listou o catálogo: %', r -> 'modulos';
  END IF;

  BEGIN
    PERFORM public.plataforma_definir_modulo('frota', false);
    RAISE EXCEPTION 'desligou a Frota com o Diesel e as Preventivas ligados';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM NOT LIKE '%dependem dele%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.plataforma_definir_modulo('admin', false);
    RAISE EXCEPTION 'desligou módulo obrigatório';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM NOT LIKE '%obrigatório%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.plataforma_definir_modulo('inexistente', true);
    RAISE EXCEPTION 'ligou módulo fora do catálogo';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM NOT LIKE 'MODULO_DESCONHECIDO%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.plataforma_definir_modulo('frota', true, '{"limite": {"x": 1}}');
    RAISE EXCEPTION 'aceitou config com valor composto';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM NOT LIKE 'CONFIG_INVALIDA%' THEN RAISE; END IF;
  END;

  r := public.plataforma_definir_modulo('diesel', false);
  IF (r ->> 'ativo')::boolean THEN RAISE EXCEPTION 'diesel não desligou: %', r; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(public.meu_perfil() -> 'modulos') m WHERE m ->> 'id' = 'diesel') THEN
    RAISE EXCEPTION 'diesel desligado continuou no meu_perfil';
  END IF;
  r := public.plataforma_definir_modulo('diesel', true);
  IF NOT (r ->> 'ativo')::boolean THEN RAISE EXCEPTION 'diesel não religou: %', r; END IF;

  r := public.plataforma_definir_modulo('frota', true, '{"limite_km_dia": 150}');
  IF (r -> 'config' ->> 'limite_km_dia')::int <> 150 THEN RAISE EXCEPTION 'config não gravou: %', r; END IF;

  r := public.plataforma_modulos();
  IF (SELECT count(*) FROM jsonb_array_elements(r -> 'historico') h
      WHERE h ->> 'modulo' = 'diesel' AND h ->> 'por' = 'OPERADOR FICTICIO') < 2 THEN
    RAISE EXCEPTION 'histórico sem o desliga/religa do operador: %', r -> 'historico';
  END IF;
END $$;
RESET ROLE;
ROLLBACK;
SQL

# Assinatura adulterada: a 0012 para e diz qual migração mudou.
m12="$(ls "$raiz"/banco/migracoes/0012_*.sql)"
if saida="$({ echo "UPDATE public.migracoes_aplicadas SET checksum = md5('adulterado') WHERE arquivo LIKE '0005\_%';"; cat "$m12"; } | sql -1 2>&1)"; then
  echo "a 0012 aceitou uma migração com assinatura adulterada" >&2
  exit 1
fi
if ! grep -q "0005_offline_qr.sql mudou depois de aplicada" <<<"$saida"; then
  echo "a 0012 parou, mas sem dizer qual migração mudou:" >&2
  echo "$saida" >&2
  exit 1
fi
echo "   assinatura adulterada: recusada"
fi

ultima="${migracoes[${#migracoes[@]}-1]}"
reversao="$(reversao_de "$ultima")"
etapa "4. reversão da última migração: $(basename "$ultima")"
if [ -z "$reversao" ]; then
  echo "a última migração não tem arquivo em reverter/" >&2
  exit 1
fi
echo "   reverte (duas vezes)"
# Reversão que apaga dados pede confirmação explícita (app.reverter_apaga_dados).
{ echo "SET LOCAL app.reverter_apaga_dados = 'sim';"; cat "$reversao"; } | sql -1
{ echo "SET LOCAL app.reverter_apaga_dados = 'sim';"; cat "$reversao"; } | sql -1
conferencia="$raiz/banco/docs/reverter_$(numero_de "$ultima").sql"
if [ -f "$conferencia" ]; then
  echo "   confere $(basename "$conferencia")"
  sql -1 -f "$conferencia"
fi
echo "   reaplica (duas vezes)"
sql -1 -f "$ultima"
sql -1 -f "$ultima"
rodar_testes_de_regressao

echo
echo "sql local ok"
