alter table public.transactions
  add column source_cop_rate numeric,
  add column source_cop_rate_date date,
  add column source_cop_rate_source text,
  add column destination_cop_rate numeric,
  add column destination_cop_rate_date date,
  add column destination_cop_rate_source text;

alter table public.transactions
  add constraint transactions_source_cop_rate_positive
    check (source_cop_rate is null or source_cop_rate > 0),
  add constraint transactions_destination_cop_rate_positive
    check (destination_cop_rate is null or destination_cop_rate > 0),
  add constraint transactions_source_cop_rate_source_check
    check (source_cop_rate_source is null or source_cop_rate_source in ('cop', 'frankfurter_reference', 'manual')),
  add constraint transactions_destination_cop_rate_source_check
    check (destination_cop_rate_source is null or destination_cop_rate_source in ('cop', 'frankfurter_reference', 'manual')),
  add constraint transactions_source_cop_rate_fields_check
    check ((source_cop_rate is null and source_cop_rate_date is null and source_cop_rate_source is null)
      or (source_cop_rate is not null and source_cop_rate_date is not null and source_cop_rate_source is not null)),
  add constraint transactions_destination_cop_rate_fields_check
    check ((destination_cop_rate is null and destination_cop_rate_date is null and destination_cop_rate_source is null)
      or (destination_cop_rate is not null and destination_cop_rate_date is not null and destination_cop_rate_source is not null));

create or replace function public.validate_transaction_cop_reference_rates()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_source_currency text;
  v_destination_currency text;
  v_legacy_unchanged boolean := false;
begin
  select a.currency_code into v_source_currency
  from public.accounts a
  where a.id = new.account_id and a.user_id = new.user_id;

  if v_source_currency is null then
    raise exception 'Transaction source account is unavailable';
  end if;

  if v_source_currency = 'COP' then
    new.source_cop_rate := 1;
    new.source_cop_rate_date := new.occurred_at;
    new.source_cop_rate_source := 'cop';
  elsif (new.source_cop_rate is null or new.source_cop_rate_date is null or new.source_cop_rate_source is null)
    and new.status = 'confirmada' then
    v_legacy_unchanged := tg_op = 'UPDATE'
      and old.status = 'confirmada'
      and old.source_cop_rate is null
      and old.account_id = new.account_id
      and old.wallet_id is not distinct from new.wallet_id
      and old.type = new.type
      and old.amount = new.amount
      and old.occurred_at = new.occurred_at;
    if not v_legacy_unchanged then
      raise exception 'A COP reference rate is required for a confirmed foreign-currency transaction';
    end if;
  end if;

  if new.type = 'Transferencia' and new.destination_account_id is not null then
    select a.currency_code into v_destination_currency
    from public.accounts a
    where a.id = new.destination_account_id and a.user_id = new.user_id;
    if v_destination_currency is null then
      raise exception 'Transaction destination account is unavailable';
    end if;
    if v_destination_currency = 'COP' then
      new.destination_cop_rate := 1;
      new.destination_cop_rate_date := new.occurred_at;
      new.destination_cop_rate_source := 'cop';
    elsif (new.destination_cop_rate is null or new.destination_cop_rate_date is null or new.destination_cop_rate_source is null)
      and new.status = 'confirmada' then
      v_legacy_unchanged := tg_op = 'UPDATE'
        and old.status = 'confirmada'
        and old.destination_cop_rate is null
        and old.destination_account_id = new.destination_account_id
        and old.destination_wallet_id is not distinct from new.destination_wallet_id
        and old.type = new.type
        and old.destination_amount is not distinct from new.destination_amount
        and old.occurred_at = new.occurred_at;
      if not v_legacy_unchanged then
        raise exception 'A COP reference rate is required for a confirmed foreign-currency transfer destination';
      end if;
    end if;
  else
    new.destination_cop_rate := null;
    new.destination_cop_rate_date := null;
    new.destination_cop_rate_source := null;
  end if;
  return new;
end;
$$;

revoke all on function public.validate_transaction_cop_reference_rates() from public, anon, authenticated;

create trigger transactions_validate_cop_reference_rates
before insert or update on public.transactions
for each row execute function public.validate_transaction_cop_reference_rates();
