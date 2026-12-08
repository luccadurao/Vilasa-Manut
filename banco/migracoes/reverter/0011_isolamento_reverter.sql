-- =============================================================================
-- 0011_isolamento_reverter.sql — plataforma
-- Desfaz a 0011: tira as políticas "isolamento", volta as políticas por nome
-- de cargo (0000/0001), o lancar_horimetro da 0003, apaga app.modulo_ativo_na,
-- app.isolar_tabela
-- e a permissão estoque.fora_custo (com os pares de cargo). Não apaga dado de
-- negócio. Idempotente.
--   psql -1 -v ON_ERROR_STOP=1 -f este arquivo.
-- =============================================================================
SET search_path = '';

-- Se a empresa deu estoque.fora_custo a outro cargo (fora de admin, engenheiro
-- e pcm), a reversão apagaria essa escolha: só com confirmação explícita,
-- na mesma transação e antes do resto: SET LOCAL app.reverter_apaga_dados = 'sim';
DO $$
BEGIN
  IF to_regclass('public.cargo_permissoes') IS NOT NULL
     AND EXISTS (SELECT 1 FROM public.cargo_permissoes
                 WHERE permissao_id = 'estoque.fora_custo'
                   AND cargo_codigo NOT IN ('admin', 'engenheiro', 'pcm'))
     AND coalesce(current_setting('app.reverter_apaga_dados', true), '') <> 'sim' THEN
    RAISE EXCEPTION 'Reverter a 0011 apagaria estoque.fora_custo de cargos que a empresa escolheu. Confirme com app.reverter_apaga_dados = sim.';
  END IF;
END $$;

DO $$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT tablename FROM pg_policies WHERE schemaname = 'public' AND policyname = 'isolamento' LOOP
    EXECUTE format('DROP POLICY IF EXISTS isolamento ON public.%I', r.tablename);
  END LOOP;
END $$;

-- Políticas por cargo, como na 0000 e na 0001.
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['diesel_tanques', 'diesel_abastecimentos', 'diesel_carregamentos', 'diesel_estoque_diario'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_gerenciar', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_ins', t);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I AS PERMISSIVE FOR ALL TO authenticated '
      'USING ((app.tem_cargo(VARIADIC ARRAY[''pcm''::text]) OR app.tem_cargo(VARIADIC ARRAY[''engenheiro''::text]) OR app.tem_cargo(VARIADIC ARRAY[''admin''::text]))) '
      'WITH CHECK ((app.tem_cargo(VARIADIC ARRAY[''pcm''::text]) OR app.tem_cargo(VARIADIC ARRAY[''engenheiro''::text]) OR app.tem_cargo(VARIADIC ARRAY[''admin''::text])))',
      t || '_ins', t);
  END LOOP;

  FOREACH t IN ARRAY ARRAY['preventiva_estrategias', 'preventiva_pacotes', 'preventiva_listas',
                           'preventiva_lista_tarefas', 'preventiva_lista_materiais'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_gerenciar', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_w', t);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I AS PERMISSIVE FOR ALL TO authenticated '
      'USING (app.tem_cargo(VARIADIC ARRAY[''pcm''::text, ''engenheiro''::text, ''admin''::text])) '
      'WITH CHECK (app.tem_cargo(VARIADIC ARRAY[''pcm''::text, ''engenheiro''::text, ''admin''::text]))',
      t || '_w', t);
  END LOOP;
END $$;

DROP POLICY IF EXISTS nfora_gerenciar ON public.notas_fora_do_custo;
DROP POLICY IF EXISTS nfora_all ON public.notas_fora_do_custo;
CREATE POLICY nfora_all ON public.notas_fora_do_custo AS PERMISSIVE FOR ALL TO authenticated
  USING (app.tem_cargo(VARIADIC ARRAY['admin'::text, 'engenheiro'::text, 'pcm'::text]))
  WITH CHECK (app.tem_cargo(VARIADIC ARRAY['admin'::text, 'engenheiro'::text, 'pcm'::text]));

DROP POLICY IF EXISTS admaud_ver ON public.admin_auditoria;
DROP POLICY IF EXISTS admaud_inserir ON public.admin_auditoria;
DROP POLICY IF EXISTS admaud_ins ON public.admin_auditoria;
DROP POLICY IF EXISTS admaud_sel ON public.admin_auditoria;
CREATE POLICY admaud_ins ON public.admin_auditoria AS PERMISSIVE FOR INSERT TO authenticated
  WITH CHECK (app.tem_cargo(VARIADIC ARRAY['admin'::text]));
CREATE POLICY admaud_sel ON public.admin_auditoria AS PERMISSIVE FOR SELECT TO authenticated
  USING (app.tem_cargo(VARIADIC ARRAY['admin'::text]));

DROP POLICY IF EXISTS cfg_alterar ON public.configuracoes_sistema;
DROP POLICY IF EXISTS cfg_upd_admin ON public.configuracoes_sistema;
CREATE POLICY cfg_upd_admin ON public.configuracoes_sistema AS PERMISSIVE FOR UPDATE TO authenticated
  USING ((SELECT app.tem_cargo('admin'))) WITH CHECK ((SELECT app.tem_cargo('admin')));

-- lancar_horimetro da 0003 (sem a checagem do módulo).
CREATE OR REPLACE FUNCTION public.lancar_horimetro(
  p_equipamento uuid,
  p_leitura numeric,
  p_operador text DEFAULT ''::text,
  p_registrado_em timestamptz DEFAULT NULL,
  p_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_eq public.equipamentos%rowtype;
  v_id uuid := coalesce(p_id, gen_random_uuid());
  v_op text := left(btrim(coalesce(p_operador, '')), 80);
  v_quando timestamptz := least(coalesce(p_registrado_em, now()), now());
  v_ultimo timestamptz; v_limite numeric; v_atual numeric; v_med text;
BEGIN
  IF p_equipamento IS NULL OR p_leitura IS NULL OR p_leitura <= 0 THEN
    RAISE EXCEPTION 'LEITURA_INVALIDA: informe a leitura do painel.' USING ERRCODE = 'P0001';
  END IF;
  IF v_op = '' THEN RAISE EXCEPTION 'OPERADOR_OBRIGATORIO: informe matrícula ou nome.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM public.diario_horimetro WHERE id = v_id) THEN
    RETURN jsonb_build_object('ok', true, 'duplicado', true);
  END IF;
  SELECT * INTO v_eq FROM public.equipamentos WHERE id = p_equipamento FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'EQUIPAMENTO_NAO_ENCONTRADO' USING ERRCODE = 'P0001'; END IF;
  v_med := CASE WHEN upper(coalesce(v_eq.unidade_medida, 'H')) = 'KM' THEN 'KM' ELSE 'H' END;
  v_limite := app.limite_salto_da_empresa(v_eq.unidade_medida, v_eq.horimetro_atualizado_em, v_quando, v_eq.empresa_id);
  v_atual := coalesce(v_eq.horimetro_atual, 0);
  SELECT max(registrado_em) INTO v_ultimo
    FROM public.diario_horimetro
   WHERE equipamento_id = p_equipamento AND empresa_id = v_eq.empresa_id AND medidor = v_med;

  IF v_atual > 0 AND p_leitura < v_atual THEN
    IF v_ultimo IS NOT NULL AND v_quando < v_ultimo THEN
      INSERT INTO public.diario_horimetro
        (id, equipamento_id, leitura, operador_nome, registrado_em, medidor, empresa_id)
      VALUES (v_id, p_equipamento, p_leitura, v_op, v_quando, v_med, v_eq.empresa_id);
      RETURN jsonb_build_object('ok', true, 'atrasado', true, 'horimetro_atual', v_atual);
    END IF;
    RAISE EXCEPTION 'LEITURA_MENOR: a leitura % é menor que a atual (%).', p_leitura, v_atual USING ERRCODE = 'P0001';
  END IF;
  IF v_atual > 0 AND (p_leitura - v_atual) > v_limite THEN
    RAISE EXCEPTION 'SALTO_ALTO: desde a última leitura o máximo possível seria subir % (subiu %).',
      round(v_limite, 1), round(p_leitura - v_atual, 1) USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.diario_horimetro
    (id, equipamento_id, leitura, operador_nome, registrado_em, medidor, empresa_id)
  VALUES (v_id, p_equipamento, p_leitura, v_op, v_quando, v_med, v_eq.empresa_id);
  UPDATE public.equipamentos
     SET horimetro_atual = p_leitura, horimetro_atualizado_em = v_quando
   WHERE id = p_equipamento AND empresa_id = v_eq.empresa_id;
  RETURN jsonb_build_object('ok', true, 'horimetro_atual', p_leitura);
END
$function$;

DROP FUNCTION IF EXISTS app.modulo_ativo_na(uuid, text);
DROP FUNCTION IF EXISTS app.isolar_tabela(text, text);

DELETE FROM public.cargo_permissoes WHERE permissao_id = 'estoque.fora_custo';
DELETE FROM public.permissoes WHERE id = 'estoque.fora_custo';

DELETE FROM public.migracoes_aplicadas
WHERE escopo = 'plataforma' AND arquivo = '0011_isolamento.sql';
