CREATE OR REPLACE FUNCTION public.assign_rollover_category(
  p_review_id uuid,
  p_category_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  requesting_user_id uuid := auth.uid();
  rollover_review public.budget_rollover_reviews%ROWTYPE;
  affected_category_id uuid;
  category_rollover numeric;
BEGIN
  IF requesting_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT *
    INTO rollover_review
  FROM public.budget_rollover_reviews
  WHERE id = p_review_id
    AND user_id = requesting_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Rollover review not found';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('budget-rollover:' || rollover_review.target_period_month::text));

  IF rollover_review.amount <= 0 THEN
    RAISE EXCEPTION 'Rollover amount must be positive';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.categories
    WHERE id = p_category_id
      AND user_id = requesting_user_id
  ) THEN
    RAISE EXCEPTION 'Category not found';
  END IF;

  UPDATE public.budget_rollover_reviews
  SET category_id = p_category_id,
      status = 'assigned',
      updated_at = now()
  WHERE id = rollover_review.id;

  FOR affected_category_id IN
    SELECT DISTINCT categories.category_id
    FROM unnest(ARRAY[rollover_review.category_id, p_category_id]) AS categories(category_id)
    WHERE categories.category_id IS NOT NULL
  LOOP
    SELECT coalesce(sum(amount), 0)
      INTO category_rollover
    FROM public.budget_rollover_reviews
    WHERE user_id = requesting_user_id
      AND target_period_month = rollover_review.target_period_month
      AND category_id = affected_category_id
      AND status = 'assigned';

    INSERT INTO public.category_budgets (
      user_id,
      category_id,
      period_month,
      amount,
      rollover_amount,
      alert_threshold_percent
    )
    VALUES (
      requesting_user_id,
      affected_category_id,
      rollover_review.target_period_month,
      0,
      category_rollover,
      NULL
    )
    ON CONFLICT (user_id, category_id, period_month)
    DO UPDATE SET
      rollover_amount = EXCLUDED.rollover_amount,
      updated_at = now();
  END LOOP;
END;
$function$;

REVOKE ALL ON FUNCTION public.assign_rollover_category(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_rollover_category(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.apply_monthly_rollovers(
  p_source_month date,
  p_target_month date,
  p_rollovers jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  item jsonb;
  affected_categories jsonb := '[]'::jsonb;
  source_budget public.wallet_budgets%ROWTYPE;
  current_review public.budget_rollover_reviews%ROWTYPE;
  item_user_id uuid;
  item_wallet_id uuid;
  item_account_id uuid;
  item_category_id uuid;
  item_source_budget_id uuid;
  item_amount numeric;
  item_is_cop boolean;
  category_id_to_refresh uuid;
  category_user_to_refresh uuid;
  category_rollover numeric;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Service role required';
  END IF;

  IF date_trunc('month', p_source_month)::date <> p_source_month
    OR date_trunc('month', p_target_month)::date <> p_target_month
    OR p_target_month <> (p_source_month + interval '1 month')::date THEN
    RAISE EXCEPTION 'Invalid rollover period';
  END IF;

  IF jsonb_typeof(p_rollovers) <> 'array' THEN
    RAISE EXCEPTION 'Rollover payload must be an array';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('budget-rollover:' || p_target_month::text));

  FOR item IN SELECT value FROM jsonb_array_elements(p_rollovers)
  LOOP
    item_source_budget_id := (item->>'source_budget_id')::uuid;
    item_user_id := (item->>'user_id')::uuid;
    item_wallet_id := nullif(item->>'wallet_id', '')::uuid;
    item_account_id := nullif(item->>'account_id', '')::uuid;
    item_category_id := nullif(item->>'category_id', '')::uuid;
    item_amount := (item->>'rollover_amount')::numeric;
    item_is_cop := coalesce((item->>'is_cop_budget')::boolean, false);

    IF item_user_id IS NULL OR item_source_budget_id IS NULL OR item_amount IS NULL OR item_amount < 0
      OR ((item_wallet_id IS NULL) = (item_account_id IS NULL)) THEN
      RAISE EXCEPTION 'Invalid rollover item';
    END IF;

    SELECT * INTO source_budget
    FROM public.wallet_budgets
    WHERE id = item_source_budget_id
      AND user_id = item_user_id
      AND period_month = p_source_month
      AND wallet_id IS NOT DISTINCT FROM item_wallet_id
      AND account_id IS NOT DISTINCT FROM item_account_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Rollover source budget not found';
    END IF;

    IF item_category_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.categories
      WHERE id = item_category_id AND user_id = item_user_id
    ) THEN
      RAISE EXCEPTION 'Rollover category does not belong to its user';
    END IF;

    SELECT * INTO current_review
    FROM public.budget_rollover_reviews
    WHERE source_budget_id = item_source_budget_id
      AND target_period_month = p_target_month
    FOR UPDATE;

    IF FOUND AND item_is_cop AND current_review.category_id IS NOT NULL THEN
      affected_categories := affected_categories || jsonb_build_array(jsonb_build_object(
        'user_id', item_user_id,
        'category_id', current_review.category_id
      ));
    END IF;

    IF item_wallet_id IS NOT NULL THEN
      INSERT INTO public.wallet_budgets (user_id, wallet_id, account_id, period_month, assigned_amount, rollover_amount)
      VALUES (item_user_id, item_wallet_id, NULL, p_target_month, 0, item_amount)
      ON CONFLICT (user_id, wallet_id, period_month) WHERE wallet_id IS NOT NULL
      DO UPDATE SET rollover_amount = EXCLUDED.rollover_amount, updated_at = now();
    ELSE
      INSERT INTO public.wallet_budgets (user_id, wallet_id, account_id, period_month, assigned_amount, rollover_amount)
      VALUES (item_user_id, NULL, item_account_id, p_target_month, 0, item_amount)
      ON CONFLICT (user_id, account_id, period_month) WHERE account_id IS NOT NULL
      DO UPDATE SET rollover_amount = EXCLUDED.rollover_amount, updated_at = now();
    END IF;

    IF item_amount > 0 AND item_is_cop THEN
      INSERT INTO public.budget_rollover_reviews (
        user_id, source_budget_id, source_period_month, target_period_month,
        wallet_id, account_id, amount, category_id, status
      )
      VALUES (
        item_user_id, item_source_budget_id, p_source_month, p_target_month,
        item_wallet_id, item_account_id, item_amount, item_category_id,
        CASE WHEN item_category_id IS NULL THEN 'pending' ELSE 'assigned' END
      )
      ON CONFLICT (source_budget_id, target_period_month)
      DO UPDATE SET
        user_id = EXCLUDED.user_id,
        source_period_month = EXCLUDED.source_period_month,
        wallet_id = EXCLUDED.wallet_id,
        account_id = EXCLUDED.account_id,
        amount = EXCLUDED.amount,
        category_id = EXCLUDED.category_id,
        status = EXCLUDED.status,
        updated_at = now();
    ELSE
      DELETE FROM public.budget_rollover_reviews
      WHERE source_budget_id = item_source_budget_id
        AND target_period_month = p_target_month;
    END IF;

    IF item_is_cop AND item_category_id IS NOT NULL THEN
      affected_categories := affected_categories || jsonb_build_array(jsonb_build_object(
        'user_id', item_user_id,
        'category_id', item_category_id
      ));
    END IF;
  END LOOP;

  FOR category_user_to_refresh, category_id_to_refresh IN
    SELECT DISTINCT (value->>'user_id')::uuid, (value->>'category_id')::uuid
    FROM jsonb_array_elements(affected_categories)
  LOOP
    SELECT coalesce(sum(amount), 0)
      INTO category_rollover
    FROM public.budget_rollover_reviews
    WHERE user_id = category_user_to_refresh
      AND target_period_month = p_target_month
      AND category_id = category_id_to_refresh
      AND status = 'assigned';

    UPDATE public.category_budgets
    SET rollover_amount = category_rollover,
        updated_at = now()
    WHERE user_id = category_user_to_refresh
      AND category_id = category_id_to_refresh
      AND period_month = p_target_month;

    IF NOT FOUND AND category_rollover > 0 THEN
      INSERT INTO public.category_budgets (
        user_id, category_id, period_month, amount, rollover_amount, alert_threshold_percent
      )
      VALUES (
        category_user_to_refresh, category_id_to_refresh, p_target_month, 0, category_rollover, NULL
      )
      ON CONFLICT (user_id, category_id, period_month)
      DO UPDATE SET rollover_amount = EXCLUDED.rollover_amount, updated_at = now();
    END IF;
  END LOOP;
END;
$function$;

REVOKE ALL ON FUNCTION public.apply_monthly_rollovers(date, date, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_monthly_rollovers(date, date, jsonb) TO service_role;
