import { NextResponse, type NextRequest } from 'next/server'
import { createServiceRoleClient } from '@/lib/supabase/server'
import { hasValidCronAuthorization } from '@/lib/security/cron-auth'
import { todayInBogota } from '@/lib/date-utils'
import { positiveRollover } from '@/lib/finance/rollover'
import { calculateDailyYield } from '@/lib/yield-calculation'

const internalErrorResponse = () => NextResponse.json({ error: 'Internal server error' }, { status: 500 })

function currentMonthStart() {
  return `${todayInBogota().slice(0, 7)}-01`
}

function previousMonthOf(dateStr: string) {
  const [year, month] = dateStr.split('-').map(Number)
  const prevMonth = month === 1 ? 12 : month - 1
  const prevYear = month === 1 ? year - 1 : year
  return `${prevYear}-${String(prevMonth).padStart(2, '0')}-01`
}

export async function GET(request: NextRequest) {
  const cronSecret = process.env.CRON_SECRET
  if (!cronSecret) {
    return NextResponse.json({ error: 'Cron authentication unavailable' }, { status: 503 })
  }

  if (!hasValidCronAuthorization(request.headers.get('authorization'), cronSecret)) {
    return NextResponse.json({ error: 'No autorizado' }, { status: 401 })
  }

  const supabase = createServiceRoleClient()
  const currentMonth = currentMonthStart()
  const previousMonth = previousMonthOf(currentMonth)

  const [
    { data: previousBudgetsData, error: budgetsError },
    { data: accounts, error: accountsError },
    { data: wallets, error: walletsError },
    { data: yieldConfigs, error: yieldConfigsError },
    { data: yieldRates, error: yieldRatesError },
  ] = await Promise.all([
    supabase
      .from('wallet_budgets')
      .select('id, user_id, wallet_id, account_id, assigned_amount, total_budget, rollover_amount')
      .eq('period_month', previousMonth),
    supabase
      .from('accounts')
      .select('id, user_id, has_wallets, is_active, currency_code'),
    supabase
      .from('wallets')
      .select('id, user_id, account_id')
      .eq('is_active', true),
    supabase
      .from('yield_configs')
      .select('id, wallet_id, account_id, start_date, is_active')
      .eq('is_active', true),
    supabase
      .from('yield_rates')
      .select('config_id, ea_percent, valid_from')
      .order('valid_from'),
  ])

  if (budgetsError) {
    return internalErrorResponse()
  }
  if (accountsError) {
    return internalErrorResponse()
  }
  if (walletsError) {
    return internalErrorResponse()
  }
  if (yieldConfigsError || yieldRatesError) {
    return internalErrorResponse()
  }

  type RolloverBudget = {
    id: string
    user_id: string
    wallet_id: string | null
    account_id: string | null
    total_budget: number | null
    assigned_amount: number
    rollover_amount: number
  }
  const previousBudgets = [...(previousBudgetsData ?? [])] as RolloverBudget[]
  const existingBudgetKeys = new Set(
    previousBudgets.map((budget) => `${budget.user_id}:${budget.wallet_id ?? `account:${budget.account_id}`}`),
  )
  const destinations = [
    ...(accounts ?? [])
      .filter((account) => account.is_active && !account.has_wallets)
      .map((account) => ({ user_id: account.user_id, wallet_id: null, account_id: account.id })),
    ...(wallets ?? []).map((wallet) => ({ user_id: wallet.user_id, wallet_id: wallet.id, account_id: null })),
  ]
  const currencyByAccountId = new Map((accounts ?? []).map((account) => [account.id, account.currency_code]))
  const accountIdByWalletId = new Map((wallets ?? []).map((wallet) => [wallet.id, wallet.account_id]))

  for (const destination of destinations) {
    const key = `${destination.user_id}:${destination.wallet_id ?? `account:${destination.account_id}`}`
    if (existingBudgetKeys.has(key)) continue

    const { data: createdBudget, error: createBudgetError } = await supabase
      .from('wallet_budgets')
      .insert({
        user_id: destination.user_id,
        wallet_id: destination.wallet_id,
        account_id: destination.account_id,
        period_month: previousMonth,
        assigned_amount: 0,
        rollover_amount: 0,
      })
      .select('id, user_id, wallet_id, account_id, assigned_amount, total_budget, rollover_amount')
      .single()

    if (createBudgetError) {
      return internalErrorResponse()
    }
    previousBudgets.push(createdBudget as RolloverBudget)
    existingBudgetKeys.add(key)
  }

  const results: Array<{
    wallet_id: string | null
    account_id: string | null
    rollover_amount: number
    category_id: string | null
    category_name: string | null
    category_status: 'assigned' | 'manual_selection_required'
  }> = []
  const categoryRollovers = new Map<string, number>()
  type TransferRow = { amount: number; destination_amount: number | null; wallet_id: string | null; account_id: string; destination_wallet_id: string | null; destination_account_id: string | null; occurred_at: string }
  const transferRowsByUser = new Map<string, TransferRow[]>()
  for (const budget of previousBudgets ?? []) {
    let spentQuery = supabase
      .from('transactions')
      .select('amount, category_id, type, savings_operation, occurred_at')
      .eq('user_id', budget.user_id)
      .eq('month', previousMonth)
      .eq('status', 'confirmada')

    spentQuery = budget.wallet_id
      ? spentQuery.eq('wallet_id', budget.wallet_id)
      : spentQuery.eq('account_id', budget.account_id!).is('wallet_id', null)

    const { data: spentRows, error: spentError } = await spentQuery
    if (spentError) {
      return internalErrorResponse()
    }

    const spent = (spentRows ?? [])
      .filter((row) => row.type === 'Gasto')
      .reduce((sum, row) => sum + Number(row.amount), 0)
    const savingsNet = (spentRows ?? [])
      .filter((row) => row.type === 'Ahorro')
      .reduce((sum, row) => sum + (row.savings_operation === 'ingreso' ? Number(row.amount) : -Number(row.amount)), 0)
    if (!transferRowsByUser.has(budget.user_id)) {
      const rows: TransferRow[] = []
      for (let from = 0; ; from += 500) {
        const { data, error } = await supabase.from('transactions')
          .select('amount, destination_amount, wallet_id, account_id, destination_wallet_id, destination_account_id, occurred_at')
          .eq('user_id', budget.user_id)
          .eq('type', 'Transferencia')
          .eq('status', 'confirmada')
          .gte('occurred_at', previousMonth)
          .lt('occurred_at', currentMonth)
          .order('id')
          .range(from, from + 499)
        if (error) return internalErrorResponse()
        rows.push(...(data ?? []))
        if (!data || data.length < 500) break
      }
      transferRowsByUser.set(budget.user_id, rows)
    }
    const transferRows = transferRowsByUser.get(budget.user_id) ?? []
    const transferOut = transferRows
      .filter((row) => budget.wallet_id ? row.wallet_id === budget.wallet_id : row.account_id === budget.account_id && !row.wallet_id)
      .reduce((sum, row) => sum + Number(row.amount), 0)
    const transferIn = transferRows
      .filter((row) => budget.wallet_id ? row.destination_wallet_id === budget.wallet_id : row.destination_account_id === budget.account_id && !row.destination_wallet_id)
      .reduce((sum, row) => sum + Number(row.destination_amount ?? row.amount), 0)
    const yieldConfig = (yieldConfigs ?? []).find((config) => budget.wallet_id
      ? config.wallet_id === budget.wallet_id
      : config.account_id === budget.account_id)
    const rates = yieldConfig
      ? (yieldRates ?? [])
          .filter((rate) => rate.config_id === yieldConfig.id)
          .map((rate) => ({ eaPercent: Number(rate.ea_percent), validFrom: rate.valid_from }))
      : []
    const yieldMovements = [
      ...(spentRows ?? [])
        .filter((row) => row.type !== 'Transferencia')
        .map((row) => ({
          date: row.occurred_at,
          amount: row.type === 'Ingreso' || (row.type === 'Ahorro' && row.savings_operation === 'ingreso')
            ? Number(row.amount)
            : -Number(row.amount),
        })),
      ...transferRows
        .filter((row) => budget.wallet_id
          ? row.wallet_id === budget.wallet_id || row.destination_wallet_id === budget.wallet_id
          : row.account_id === budget.account_id && !row.wallet_id
            || row.destination_account_id === budget.account_id && !row.destination_wallet_id)
        .map((row) => ({
          date: row.occurred_at,
          amount: budget.wallet_id
            ? row.destination_wallet_id === budget.wallet_id
              ? Number(row.destination_amount ?? row.amount)
              : -Number(row.amount)
            : row.destination_account_id === budget.account_id && !row.destination_wallet_id
              ? Number(row.destination_amount ?? row.amount)
              : -Number(row.amount),
        })),
    ]
    const yieldAmount = yieldConfig
      ? calculateDailyYield({
          openingBalance: Number(budget.rollover_amount),
          periodStart: previousMonth,
          periodEnd: currentMonth,
          activationDate: yieldConfig.start_date,
          movements: yieldMovements,
          rates,
        })
      : 0
    const fundedAmount = Number(budget.total_budget ?? (Number(budget.assigned_amount) + Number(budget.rollover_amount)))
    const leftover = positiveRollover({ funded: fundedAmount, spent, savingsNet, transferIn, transferOut, yieldAmount })
    const budgetAccountId = budget.account_id ?? accountIdByWalletId.get(budget.wallet_id ?? '')
    const isCopBudget = budgetAccountId ? currencyByAccountId.get(budgetAccountId) === 'COP' : false
    const categoryIdsInSpent = Array.from(new Set(
      (spentRows ?? [])
        .filter((row) => (row.type === 'Gasto' || row.type === 'Ahorro') && row.category_id)
        .map((row) => row.category_id as string)
    ))

    const { data: previousCategoryBudgets, error: categoryBudgetsError } = await supabase
      .from('category_budgets')
      .select('category_id')
      .eq('user_id', budget.user_id)
      .eq('period_month', previousMonth)
      .in('category_id', categoryIdsInSpent.length > 0 ? categoryIdsInSpent : ['00000000-0000-0000-0000-000000000000'])

    if (categoryBudgetsError) {
      return internalErrorResponse()
    }
    const matchingCategoryIds = Array.from(new Set((previousCategoryBudgets ?? []).map((row) => row.category_id)))
    const categoryId = matchingCategoryIds.length === 1 ? matchingCategoryIds[0] : null

    let currentQuery = supabase
      .from('wallet_budgets')
      .select('id')
      .eq('user_id', budget.user_id)
      .eq('period_month', currentMonth)

    currentQuery = budget.wallet_id
      ? currentQuery.eq('wallet_id', budget.wallet_id)
      : currentQuery.eq('account_id', budget.account_id!).is('wallet_id', null)

    const { data: existingCurrent, error: currentError } = await currentQuery.maybeSingle()
    if (currentError) {
      return internalErrorResponse()
    }

    const budgetQuery = existingCurrent
      ? supabase.from('wallet_budgets').update({ rollover_amount: leftover }).eq('id', existingCurrent.id)
      : supabase.from('wallet_budgets').insert({
          user_id: budget.user_id,
          wallet_id: budget.wallet_id,
          account_id: budget.account_id,
          period_month: currentMonth,
          assigned_amount: 0,
          rollover_amount: leftover,
        })

    const { error: budgetError } = await budgetQuery
    if (budgetError) {
      return internalErrorResponse()
    }

    if (leftover > 0 && isCopBudget) {
      const { error: reviewError } = await supabase
        .from('budget_rollover_reviews')
        .upsert({
          user_id: budget.user_id,
          source_budget_id: budget.id,
          source_period_month: previousMonth,
          target_period_month: currentMonth,
          wallet_id: budget.wallet_id,
          account_id: budget.account_id,
          amount: leftover,
          category_id: categoryId,
          status: categoryId ? 'assigned' : 'pending',
        }, { onConflict: 'source_budget_id,target_period_month' })

      if (reviewError) {
        return internalErrorResponse()
      }
      if (categoryId) {
        const key = `${budget.user_id}:${categoryId}`
        categoryRollovers.set(key, (categoryRollovers.get(key) ?? 0) + leftover)
      }
    } else {
      const { error: zeroReviewError } = await supabase
        .from('budget_rollover_reviews')
        .delete()
        .eq('source_budget_id', budget.id)
        .eq('target_period_month', currentMonth)
        .eq('status', 'pending')

      if (zeroReviewError) {
        return internalErrorResponse()
      }
    }

    results.push({
      wallet_id: budget.wallet_id,
      account_id: budget.account_id,
      rollover_amount: leftover,
      category_id: categoryId,
      category_name: null,
      category_status: categoryId ? 'assigned' : 'manual_selection_required',
    })
  }

  for (const [key, rolloverAmount] of Array.from(categoryRollovers.entries())) {
    const [userId, categoryId] = key.split(':')
    const { data: currentCategoryBudget, error: currentCategoryError } = await supabase
      .from('category_budgets')
      .select('id')
      .eq('user_id', userId)
      .eq('category_id', categoryId)
      .eq('period_month', currentMonth)
      .maybeSingle()

    if (currentCategoryError) {
      return internalErrorResponse()
    }

    const categoryBudgetQuery = currentCategoryBudget
      ? supabase
          .from('category_budgets')
          .update({ rollover_amount: rolloverAmount })
          .eq('id', currentCategoryBudget.id)
      : supabase.from('category_budgets').insert({
          user_id: userId,
          category_id: categoryId,
          period_month: currentMonth,
          amount: 0,
          rollover_amount: rolloverAmount,
          alert_threshold_percent: null,
        })

    const { error: categoryBudgetError } = await categoryBudgetQuery
    if (categoryBudgetError) {
      return internalErrorResponse()
    }

  }

  const categoryIds = Array.from(new Set(results.flatMap((result) => result.category_id ? [result.category_id] : [])))
  if (categoryIds.length > 0) {
    const { data: categories, error: categoriesError } = await supabase
      .from('categories')
      .select('id, name')
      .in('id', categoryIds)

    if (categoriesError) {
      return internalErrorResponse()
    }

    const categoryNames = new Map((categories ?? []).map((category) => [category.id, category.name]))
    for (const result of results) {
      result.category_name = result.category_id ? categoryNames.get(result.category_id) ?? null : null
    }
  }

  return NextResponse.json({
    ok: true,
    month: currentMonth,
    processed: results.length,
    categories_assigned: results.filter((result) => result.category_status === 'assigned').length,
    manual_selection_required: results.filter((result) => result.category_status === 'manual_selection_required').length,
  })
}
