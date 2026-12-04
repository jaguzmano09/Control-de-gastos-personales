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
  review_target_month date;
  rollover_review public.budget_rollover_reviews%ROWTYPE;
  affected_category_id uuid;
  category_rollover numeric;
BEGIN
  IF requesting_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT target_period_month
    INTO review_target_month
  FROM public.budget_rollover_reviews
  WHERE id = p_review_id
    AND user_id = requesting_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Rollover review not found';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('budget-rollover:' || review_target_month::text));

  SELECT *
    INTO rollover_review
  FROM public.budget_rollover_reviews
  WHERE id = p_review_id
    AND user_id = requesting_user_id
  FOR UPDATE;

  IF NOT FOUND OR rollover_review.target_period_month <> review_target_month THEN
    RAISE EXCEPTION 'Rollover review changed during assignment';
  END IF;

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
