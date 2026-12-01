-- Conferência da reversão da 0008. Só leitura (RAISE se divergir).
-- Roda logo depois de reverter/0008_base_comum_reverter.sql (scripts/testar-sql-local.sh).
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pessoas', 'parceiros', 'centros_custo', 'unidades_medida', 'campos_extras'] LOOP
    IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
      RAISE EXCEPTION 'reversão da 0008: public.% ficou', t;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public'
             AND ((table_name = 'empresas' AND column_name IN ('fuso', 'moeda', 'locale'))
               OR (table_name = 'perfis_usuarios' AND column_name = 'pessoa_id'))) THEN
    RAISE EXCEPTION 'reversão da 0008: coluna nova ficou';
  END IF;
  IF position('''locale''' IN pg_get_functiondef('public.meu_perfil()'::regprocedure)) > 0
     OR position('cargos_nomes' IN pg_get_functiondef('public.meu_perfil()'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'reversão da 0008: meu_perfil precisava voltar ao texto da 0007';
  END IF;
  IF EXISTS (SELECT 1 FROM public.permissoes WHERE id LIKE 'nucleo.cadastros.%') THEN
    RAISE EXCEPTION 'reversão da 0008: permissões nucleo.cadastros.* ficaram';
  END IF;
  IF EXISTS (SELECT 1 FROM public.migracoes_aplicadas WHERE arquivo = '0008_base_comum.sql') THEN
    RAISE EXCEPTION 'reversão da 0008: o registro em migracoes_aplicadas ficou';
  END IF;
END $$;
