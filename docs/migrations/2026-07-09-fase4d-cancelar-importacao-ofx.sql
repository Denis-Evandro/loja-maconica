-- ===========================================================================
-- MIGRATION - FASE 4D do plano "Financeiro: Contas e Conciliacao"
-- Data:   2026-07-09
-- Plano:  docs/plano-financeiro-contas-conciliacao.md  (Fase 4)
-- Depende de: Fase 4A (importacoes_ofx + extratos_bancarios).
-- Status: AGUARDANDO REVISAO - NAO APLICAR SEM:
--   1) Snapshot/backup do banco;
--   2) Confirmacao de que Fase 4A ja foi aplicada;
--   3) Confirmacao de que public.is_financeiro_editor() existe.
--
-- O que entra:
--   * Tabela importacoes_ofx_canceladas para auditoria do cancelamento.
--   * RPC public.cancelar_importacao_ofx(uuid, text)
--     - SECURITY DEFINER, com checagem explicita de is_financeiro_editor().
--     - Exige motivo.
--     - Recusa cancelar importacao com linhas conciliadas.
--     - Guarda snapshot da importacao e das linhas.
--     - Apaga extratos_bancarios da importacao e depois importacoes_ofx.
--
-- Por que apaga linhas ativas:
--   A importacao errada (ex.: OFX da conta corrente enviado na poupanca)
--   precisa sair do fluxo operacional e permitir nova importacao na conta
--   correta. A auditoria fica preservada em importacoes_ofx_canceladas.
-- ===========================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS public.importacoes_ofx_canceladas (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  importacao_id      uuid NOT NULL,
  conta_bancaria_id  uuid NOT NULL,
  arquivo_nome       text NOT NULL,
  arquivo_hash       text NOT NULL,
  periodo_inicio     date NOT NULL,
  periodo_fim        date NOT NULL,
  total_linhas       int NOT NULL DEFAULT 0,
  total_pendentes    int NOT NULL DEFAULT 0,
  total_ignoradas    int NOT NULL DEFAULT 0,
  total_conciliadas  int NOT NULL DEFAULT 0,
  motivo             text NOT NULL,
  importacao_snapshot jsonb NOT NULL,
  linhas_snapshot     jsonb NOT NULL DEFAULT '[]'::jsonb,
  cancelado_por      uuid NOT NULL DEFAULT auth.uid(),
  cancelado_em       timestamptz NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'importacoes_ofx_canceladas_por_fk'
  ) THEN
    ALTER TABLE public.importacoes_ofx_canceladas
      ADD CONSTRAINT importacoes_ofx_canceladas_por_fk
      FOREIGN KEY (cancelado_por) REFERENCES auth.users(id) ON DELETE RESTRICT;
  END IF;
END $$;

ALTER TABLE public.importacoes_ofx_canceladas ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS importacoes_ofx_canceladas_select
  ON public.importacoes_ofx_canceladas;

CREATE POLICY importacoes_ofx_canceladas_select
  ON public.importacoes_ofx_canceladas
  FOR SELECT
  USING (public.is_financeiro_editor());

CREATE INDEX IF NOT EXISTS importacoes_ofx_canceladas_conta_data_idx
  ON public.importacoes_ofx_canceladas (conta_bancaria_id, cancelado_em DESC);

CREATE OR REPLACE FUNCTION public.cancelar_importacao_ofx(
  p_importacao_id uuid,
  p_motivo        text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_imp          public.importacoes_ofx%ROWTYPE;
  v_pendentes    int := 0;
  v_ignoradas    int := 0;
  v_conciliadas  int := 0;
  v_total        int := 0;
  v_linhas       jsonb := '[]'::jsonb;
BEGIN
  IF NOT public.is_financeiro_editor() THEN
    RAISE EXCEPTION 'Sem permissao para cancelar importacao OFX.'
      USING ERRCODE = '42501';
  END IF;

  IF COALESCE(NULLIF(trim(p_motivo), ''), '') = '' THEN
    RAISE EXCEPTION 'Motivo obrigatorio para cancelar importacao OFX.'
      USING ERRCODE = '22023';
  END IF;

  SELECT *
    INTO v_imp
    FROM public.importacoes_ofx
   WHERE id = p_importacao_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Importacao OFX inexistente: %', p_importacao_id
      USING ERRCODE = '23503';
  END IF;

  SELECT
    count(*)::int,
    (count(*) FILTER (WHERE status_conciliacao = 'pendente'))::int,
    (count(*) FILTER (WHERE status_conciliacao = 'ignorado'))::int,
    (count(*) FILTER (WHERE status_conciliacao = 'conciliado'))::int,
    COALESCE(jsonb_agg(to_jsonb(e) ORDER BY e.data, e.ordem_no_arquivo), '[]'::jsonb)
  INTO v_total, v_pendentes, v_ignoradas, v_conciliadas, v_linhas
  FROM public.extratos_bancarios e
  WHERE e.importacao_id = p_importacao_id;

  IF v_conciliadas > 0 THEN
    RAISE EXCEPTION
      'Esta importacao tem % linha(s) conciliada(s). Desfaca as conciliacoes antes de cancelar.',
      v_conciliadas
      USING ERRCODE = '23514';
  END IF;

  INSERT INTO public.importacoes_ofx_canceladas (
    importacao_id, conta_bancaria_id, arquivo_nome, arquivo_hash,
    periodo_inicio, periodo_fim, total_linhas, total_pendentes,
    total_ignoradas, total_conciliadas, motivo, importacao_snapshot,
    linhas_snapshot
  ) VALUES (
    v_imp.id, v_imp.conta_bancaria_id, v_imp.arquivo_nome, v_imp.arquivo_hash,
    v_imp.periodo_inicio, v_imp.periodo_fim, v_total, v_pendentes,
    v_ignoradas, v_conciliadas, trim(p_motivo), to_jsonb(v_imp),
    v_linhas
  );

  DELETE FROM public.extratos_bancarios
   WHERE importacao_id = p_importacao_id;

  DELETE FROM public.importacoes_ofx
   WHERE id = p_importacao_id;

  RETURN jsonb_build_object(
    'importacao_id', p_importacao_id,
    'status', 'cancelada',
    'total_linhas', v_total,
    'pendentes', v_pendentes,
    'ignoradas', v_ignoradas,
    'conciliadas', v_conciliadas
  );
END;
$$;

COMMENT ON FUNCTION public.cancelar_importacao_ofx(uuid, text) IS
  'Fase 4D - cancela uma importacao OFX sem linhas conciliadas, preservando '
  'snapshot em importacoes_ofx_canceladas e removendo as linhas operacionais.';

REVOKE EXECUTE ON FUNCTION public.cancelar_importacao_ofx(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cancelar_importacao_ofx(uuid, text) TO authenticated;

GRANT SELECT ON public.importacoes_ofx_canceladas TO authenticated;

COMMIT;

-- ===========================================================================
-- POS-CHECK (comentado)
-- ===========================================================================
-- SELECT table_name FROM information_schema.tables
--  WHERE table_schema='public'
--    AND table_name='importacoes_ofx_canceladas';
-- SELECT proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--  WHERE n.nspname='public' AND p.proname='cancelar_importacao_ofx';
--
-- ROLLBACK:
--   BEGIN;
--   DROP FUNCTION IF EXISTS public.cancelar_importacao_ofx(uuid, text);
--   DROP TABLE IF EXISTS public.importacoes_ofx_canceladas;
--   COMMIT;
-- ===========================================================================
