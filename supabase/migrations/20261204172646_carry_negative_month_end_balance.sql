-- Carry the signed closing available amount into the next month.

-- The deficit reduces the next period while confirmed funding still permits expense entry.

ALTER TABLE public.wallet_budgets DROP CONSTRAINT IF EXISTS wallet_budgets_rollover_amount_check;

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

    IF item_user_id IS NULL OR item_source_budget_id IS NULL OR item_amount IS NULL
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

    IF item_amount <> 0 AND item_is_cop THEN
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

    IF NOT FOUND AND category_rollover <> 0 THEN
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

  IF rollover_review.amount = 0 THEN
    RAISE EXCEPTION 'Rollover amount must be nonzero';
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

create or replace function public.get_transaction_location_status(p_period_month date)
returns table (
  location_type text,
  location_id uuid,
  account_id uuid,
  account_name text,
  location_name text,
  category_id uuid,
  category_name text,
  assigned_amount numeric,
  rollover_amount numeric,
  transfer_in numeric,
  transfer_out numeric,
  spent numeric,
  available_amount numeric,
  budget_assigned boolean
)
language sql
stable
security invoker
set search_path = ''
as $$
  with targets as (
    select
      'account'::text as location_type,
      a.id as location_id,
      a.id as account_id,
      a.name as account_name,
      a.name as location_name,
      a.category_id
    from public.accounts a
    where a.user_id = (select auth.uid())
      and not a.has_wallets
      and not exists (select 1 from public.wallets w where w.account_id = a.id)

    union all

    select
      'wallet'::text as location_type,
      w.id as location_id,
      a.id as account_id,
      a.name as account_name,
      w.name as location_name,
      w.category_id
    from public.wallets w
    join public.accounts a on a.id = w.account_id and a.user_id = w.user_id
    where w.user_id = (select auth.uid())
  ), budgets as (
    select
      'wallet'::text as location_type,
      b.wallet_id as location_id,
      b.assigned_amount,
      b.rollover_amount
    from public.wallet_budgets b
    where b.user_id = (select auth.uid())
      and b.period_month = p_period_month
      and b.wallet_id is not null

    union all

    select
      'account'::text as location_type,
      b.account_id as location_id,
      b.assigned_amount,
      b.rollover_amount
    from public.wallet_budgets b
    where b.user_id = (select auth.uid())
      and b.period_month = p_period_month
      and b.account_id is not null
      and b.wallet_id is null
  ), flows as (
    select
      'wallet'::text as location_type,
      t.wallet_id as location_id,
      0::numeric as transfer_in,
      t.amount as transfer_out,
      0::numeric as spent
    from public.transactions t
    where t.user_id = (select auth.uid())
      and t.type = 'Transferencia'
      and t.status = 'confirmada'
      and t.wallet_id is not null
      and t.occurred_at >= p_period_month
      and t.occurred_at < (p_period_month + interval '1 month')

    union all

    select
      'wallet', t.destination_wallet_id, coalesce(t.destination_amount, t.amount), 0::numeric, 0::numeric
    from public.transactions t
    where t.user_id = (select auth.uid())
      and t.type = 'Transferencia'
      and t.status = 'confirmada'
      and t.destination_wallet_id is not null
      and t.occurred_at >= p_period_month
      and t.occurred_at < (p_period_month + interval '1 month')

    union all

    select
      'account', t.account_id, 0::numeric, t.amount, 0::numeric
    from public.transactions t
    where t.user_id = (select auth.uid())
      and t.type = 'Transferencia'
      and t.status = 'confirmada'
      and t.wallet_id is null
      and t.occurred_at >= p_period_month
      and t.occurred_at < (p_period_month + interval '1 month')

    union all

    select
      'account', t.destination_account_id, coalesce(t.destination_amount, t.amount), 0::numeric, 0::numeric
    from public.transactions t
    where t.user_id = (select auth.uid())
      and t.type = 'Transferencia'
      and t.status = 'confirmada'
      and t.destination_account_id is not null
      and t.destination_wallet_id is null
      and t.occurred_at >= p_period_month
      and t.occurred_at < (p_period_month + interval '1 month')

    union all

    select 'wallet', t.wallet_id, 0::numeric, 0::numeric, t.amount
    from public.transactions t
    where t.user_id = (select auth.uid())
      and t.type = 'Gasto'
      and t.status = 'confirmada'
      and t.wallet_id is not null
      and t.occurred_at >= p_period_month
      and t.occurred_at < (p_period_month + interval '1 month')

    union all

    select 'account', t.account_id, 0::numeric, 0::numeric, t.amount
    from public.transactions t
    where t.user_id = (select auth.uid())
      and t.type = 'Gasto'
      and t.status = 'confirmada'
      and t.wallet_id is null
      and t.occurred_at >= p_period_month
      and t.occurred_at < (p_period_month + interval '1 month')
  ), flow_totals as (
    select location_type, location_id,
      sum(transfer_in) as transfer_in,
      sum(transfer_out) as transfer_out,
      sum(spent) as spent
    from flows
    group by location_type, location_id
  ), status as (
    select
      t.location_type,
      t.location_id,
      t.account_id,
      t.account_name,
      t.location_name,
      t.category_id,
      c.name as category_name,
      coalesce(b.assigned_amount, 0) as assigned_amount,
      coalesce(b.rollover_amount, 0) as rollover_amount,
      coalesce(f.transfer_in, 0) as transfer_in,
      coalesce(f.transfer_out, 0) as transfer_out,
      coalesce(f.spent, 0) as spent
    from targets t
    left join budgets b using (location_type, location_id)
    left join flow_totals f using (location_type, location_id)
    left join public.categories c on c.id = t.category_id and c.user_id = (select auth.uid())
  )
  select
    s.location_type,
    s.location_id,
    s.account_id,
    s.account_name,
    s.location_name,
    s.category_id,
    s.category_name,
    s.assigned_amount,
    s.rollover_amount,
    s.transfer_in,
    s.transfer_out,
    s.spent,
    s.assigned_amount + s.rollover_amount + s.transfer_in - s.transfer_out - s.spent,
    (s.assigned_amount > 0 or s.rollover_amount > 0 or s.transfer_in > 0)
  from status s
  order by s.account_name, s.location_type, s.location_name;
$$;

create or replace function public.validate_expense_location_budget()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  account_owner uuid;
  account_name text;
  account_category uuid;
  account_has_wallets boolean;
  location_owner uuid;
  location_name text;
  location_category uuid;
  assigned_amount numeric := 0;
  rollover_amount numeric := 0;
  transfer_in numeric := 0;
  period_start date;
begin
  if new.type <> 'Gasto' or new.status <> 'confirmada' then
    return new;
  end if;

  select a.user_id, a.name, a.category_id,
    a.has_wallets or exists (select 1 from public.wallets w where w.account_id = a.id)
    into account_owner, account_name, account_category, account_has_wallets
  from public.accounts a
  where a.id = new.account_id;
  if account_owner is distinct from new.user_id then
    raise exception 'La cuenta seleccionada no pertenece a este usuario';
  end if;

  if account_has_wallets and new.wallet_id is null then
    raise exception 'La cuenta «%» organiza su presupuesto por bolsillos. Elige el bolsillo para registrar el gasto.', account_name;
  end if;

  if new.wallet_id is not null then
    select w.user_id, w.name, w.category_id
      into location_owner, location_name, location_category
    from public.wallets w
    where w.id = new.wallet_id and w.account_id = new.account_id;
    if location_owner is distinct from new.user_id then
      raise exception 'El bolsillo seleccionado no pertenece a la cuenta elegida';
    end if;
    location_name := account_name || ' / ' || location_name;
  else
    location_owner := account_owner;
    location_name := account_name;
    location_category := account_category;
  end if;

  if location_category is null then
    raise exception 'No se puede registrar el gasto: «%» no tiene una categoría asignada. Registra primero un ingreso o una transferencia para asignarla.', location_name;
  end if;
  if new.category_id is distinct from location_category then
    raise exception 'La categoría del gasto debe coincidir con la categoría asignada a «%»', location_name;
  end if;

  period_start := date_trunc('month', new.occurred_at::timestamp)::date;
  if new.wallet_id is not null then
    select coalesce(b.assigned_amount, 0), coalesce(b.rollover_amount, 0)
      into assigned_amount, rollover_amount
    from (select 1) seed
    left join public.wallet_budgets b
      on b.user_id = new.user_id and b.wallet_id = new.wallet_id and b.period_month = period_start;
    select coalesce(sum(coalesce(t.destination_amount, t.amount)), 0) into transfer_in
    from public.transactions t
    where t.user_id = new.user_id and t.type = 'Transferencia' and t.status = 'confirmada'
      and t.destination_wallet_id = new.wallet_id and t.destination_category_id = location_category
      and t.occurred_at >= period_start and t.occurred_at < (period_start + interval '1 month');
  else
    select coalesce(b.assigned_amount, 0), coalesce(b.rollover_amount, 0)
      into assigned_amount, rollover_amount
    from (select 1) seed
    left join public.wallet_budgets b
      on b.user_id = new.user_id and b.account_id = new.account_id and b.wallet_id is null and b.period_month = period_start;
    select coalesce(sum(coalesce(t.destination_amount, t.amount)), 0) into transfer_in
    from public.transactions t
    where t.user_id = new.user_id and t.type = 'Transferencia' and t.status = 'confirmada'
      and t.destination_account_id = new.account_id and t.destination_wallet_id is null
      and t.destination_category_id = location_category
      and t.occurred_at >= period_start and t.occurred_at < (period_start + interval '1 month');
  end if;

  if assigned_amount <= 0 and rollover_amount <= 0 and transfer_in <= 0 then
    raise exception 'No se puede registrar el gasto: «%» tiene la categoría «%», pero no tiene presupuesto asignado para este mes. Registra un ingreso o recibe una transferencia en este destino.', location_name, (select c.name from public.categories c where c.id = location_category);
  end if;
  return new;
end;
$$;