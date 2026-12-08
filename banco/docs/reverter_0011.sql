-- =============================================================================
-- reverter_0011.sql — confere a reversão da 0011, só leitura.
-- =============================================================================
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND policyname = 'isolamento') THEN
    RAISE EXCEPTION 'política isolamento ficou depois da reversão';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public'
             AND policyname IN ('nfora_gerenciar', 'admaud_ver', 'admaud_inserir', 'cfg_alterar')
                OR (schemaname = 'public' AND policyname LIKE '%\_gerenciar' AND tablename LIKE ANY (ARRAY['diesel\_%', 'preventiva\_%']))) THEN
    RAISE EXCEPTION 'política nova da 0011 ficou depois da reversão';
  END IF;
  IF (SELECT count(*) FROM pg_policies WHERE schemaname = 'public'
      AND policyname IN ('diesel_tanques_ins', 'diesel_abastecimentos_ins', 'diesel_carregamentos_ins',
                         'diesel_estoque_diario_ins', 'preventiva_estrategias_w', 'preventiva_pacotes_w',
                         'preventiva_listas_w', 'preventiva_lista_tarefas_w', 'preventiva_lista_materiais_w',
                         'nfora_all', 'admaud_ins', 'admaud_sel', 'cfg_upd_admin')) <> 13 THEN
    RAISE EXCEPTION 'as políticas antigas por cargo não voltaram todas';
  END IF;
  IF to_regprocedure('app.modulo_ativo_na(uuid, text)') IS NOT NULL
     OR to_regprocedure('app.isolar_tabela(text, text)') IS NOT NULL THEN
    RAISE EXCEPTION 'função da 0011 ficou depois da reversão';
  END IF;
  IF position('MODULO_DESLIGADO' IN pg_get_functiondef('public.lancar_horimetro(uuid, numeric, text, timestamptz, uuid)'::regprocedure)) > 0 THEN
    RAISE EXCEPTION 'lancar_horimetro não voltou ao texto da 0003';
  END IF;
  IF EXISTS (SELECT 1 FROM public.permissoes WHERE id = 'estoque.fora_custo') THEN
    RAISE EXCEPTION 'permissão estoque.fora_custo ficou depois da reversão';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0011_isolamento.sql') THEN
    RAISE EXCEPTION 'registro da 0011 ficou depois da reversão';
  END IF;
END $$;
SELECT 'reverter_0011 ok' AS resultado;
