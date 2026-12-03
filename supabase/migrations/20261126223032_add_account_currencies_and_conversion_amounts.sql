-- Keep existing accounts in COP without changing historical transaction amounts.
alter table public.accounts
  add column currency_code text not null default 'COP';

alter table public.accounts
  add constraint accounts_currency_code_format
  check (currency_code ~ '^[A-Z]{3,5}$');

-- A cross-currency transfer has two actual amounts. Same-currency transfers keep
-- their legacy single-amount representation.
alter table public.transactions
  add column destination_amount numeric;

alter table public.transactions
  add constraint transactions_destination_amount_positive
  check (destination_amount is null or destination_amount > 0);

create or replace function public.validate_transaction_currency()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  source_currency text;
  target_currency text;
begin
  select a.currency_code into source_currency
  from public.accounts a where a.id = new.account_id and a.user_id = new.user_id;
  if source_currency is null then
    raise exception 'Transaction account must belong to the owner';
  end if;

  if new.source in ('ocr', 'email_webhook') and source_currency <> 'COP' then
    raise exception 'Imported movements require an explicitly verified currency';
  end if;

  if new.type <> 'Transferencia' then
    if new.destination_amount is not null then
      raise exception 'Destination amount is only valid for transfers';
    end if;
    return new;
  end if;

  select a.currency_code into target_currency
  from public.accounts a where a.id = new.destination_account_id and a.user_id = new.user_id;
  if target_currency is null then
    raise exception 'Transfer destination account must belong to the owner';
  end if;

  if source_currency = target_currency then
    if new.destination_amount is not null and new.destination_amount <> new.amount then
      raise exception 'Same-currency transfers must have equal source and destination amounts';
    end if;
  elsif new.destination_amount is null or new.destination_amount <= 0 then
    raise exception 'Cross-currency transfers require the actual destination amount';
  end if;

  return new;
end;
$$;

create trigger transactions_validate_currency
before insert or update on public.transactions
for each row execute function public.validate_transaction_currency();

create or replace function public.prevent_account_currency_rewrite()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.currency_code is distinct from old.currency_code and (
    exists (select 1 from public.transactions t where t.account_id = old.id or t.destination_account_id = old.id)
    or exists (select 1 from public.wallet_budgets b where b.account_id = old.id or b.wallet_id in (select w.id from public.wallets w where w.account_id = old.id))
    or exists (select 1 from public.yield_configs y where y.account_id = old.id or y.wallet_id in (select w.id from public.wallets w where w.account_id = old.id))
  ) then
    raise exception 'Account currency cannot change after financial activity';
  end if;
  return new;
end;
$$;

create trigger accounts_prevent_currency_rewrite
before update of currency_code on public.accounts
for each row execute function public.prevent_account_currency_rewrite();

revoke all on function public.validate_transaction_currency() from public, anon, authenticated;
revoke all on function public.prevent_account_currency_rewrite() from public, anon, authenticated;

-- Legacy category totals are COP-denominated. Location budgets retain their
-- account currency, so an income in USD cannot be added to a COP total.
-- Recompute both sides of an edit to cover month, status, category and location changes.
create or replace function public.sync_budget_from_income()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  affected_rows public.transactions[] := '{}'::public.transactions[];
  affected public.transactions;
  account_currency text;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    if old.type = 'Ingreso' then
      affected_rows := array_append(affected_rows, old);
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    if new.type = 'Ingreso' then
      affected_rows := array_append(affected_rows, new);
    end if;
  end if;

  foreach affected in array affected_rows loop
    select a.currency_code into account_currency
    from public.accounts a
    where a.id = affected.account_id and a.user_id = affected.user_id;

    if account_currency = 'COP' and affected.category_id is not null then
      insert into public.category_budgets (user_id, category_id, period_month, amount)
      values (affected.user_id, affected.category_id, affected.month, coalesce((
        select sum(t.amount)
        from public.transactions t
        join public.accounts a on a.id = t.account_id and a.user_id = t.user_id
        where t.user_id = affected.user_id
          and t.category_id = affected.category_id
          and t.month = affected.month
          and t.type = 'Ingreso' and t.status = 'confirmada'
          and a.currency_code = 'COP'
      ), 0))
      on conflict (user_id, category_id, period_month)
      do update set amount = excluded.amount;
    end if;

    if affected.wallet_id is not null then
      insert into public.wallet_budgets (user_id, wallet_id, account_id, period_month, assigned_amount)
      values (affected.user_id, affected.wallet_id, null, affected.month, coalesce((
        select sum(t.amount) from public.transactions t
        where t.user_id = affected.user_id and t.wallet_id = affected.wallet_id
          and t.month = affected.month and t.type = 'Ingreso' and t.status = 'confirmada'
      ), 0))
      on conflict (user_id, wallet_id, period_month) where wallet_id is not null
      do update set assigned_amount = excluded.assigned_amount;
    elsif affected.account_id is not null then
      insert into public.wallet_budgets (user_id, wallet_id, account_id, period_month, assigned_amount)
      values (affected.user_id, null, affected.account_id, affected.month, coalesce((
        select sum(t.amount) from public.transactions t
        where t.user_id = affected.user_id and t.account_id = affected.account_id
          and t.wallet_id is null and t.month = affected.month
          and t.type = 'Ingreso' and t.status = 'confirmada'
      ), 0))
      on conflict (user_id, account_id, period_month) where account_id is not null
      do update set assigned_amount = excluded.assigned_amount;
    end if;
  end loop;

  return null;
end;
$$;

-- Inbound transfer allocations use the amount actually received.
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
    (s.assigned_amount + s.rollover_amount > 0 or s.transfer_in > 0)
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

  if assigned_amount + rollover_amount <= 0 and transfer_in <= 0 then
    raise exception 'No se puede registrar el gasto: «%» tiene la categoría «%», pero no tiene presupuesto asignado para este mes. Registra un ingreso o recibe una transferencia en este destino.', location_name, (select c.name from public.categories c where c.id = location_category);
  end if;
  return new;
end;
$$;
