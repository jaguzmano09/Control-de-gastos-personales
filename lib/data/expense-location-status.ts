import type { createClient } from '@/lib/supabase/server'
import type { Database } from '@/lib/types/database.types'
import { getMonthSummary } from '@/lib/data/dashboard'

type SupabaseClient = Awaited<ReturnType<typeof createClient>>
export type ExpenseLocationStatus = Database['public']['Functions']['get_transaction_location_status']['Returns'][number]
export type ExpenseLocationStatusWithYield = ExpenseLocationStatus & {
  estimated_yield: number
  available_with_yield: number
}
type MonthSummary = Awaited<ReturnType<typeof getMonthSummary>>

export async function getExpenseLocationStatuses(supabase: SupabaseClient, periodMonth: string) {
  const { data, error } = await supabase.rpc('get_transaction_location_status', {
    p_period_month: periodMonth,
  })
  if (error) throw error
  return (data ?? []) as ExpenseLocationStatus[]
}

export async function getExpenseLocationStatusesWithYield(supabase: SupabaseClient, periodMonth: string) {
  const [statuses, { data: accounts, error: accountsError }] = await Promise.all([
    getExpenseLocationStatuses(supabase, periodMonth),
    supabase.from('accounts').select('currency_code'),
  ])
  if (accountsError) throw accountsError
  const currencies = Array.from(new Set((accounts ?? []).map((account) => account.currency_code)))
  const summaries = await Promise.all(currencies.map((currency) => getMonthSummary(supabase, periodMonth, currency)))

  return addEstimatedYieldToExpenseStatuses(statuses, {
    yieldByWallet: new Map(summaries.flatMap((summary) => Array.from(summary.yieldByWallet.entries()))),
    yieldByAccount: new Map(summaries.flatMap((summary) => Array.from(summary.yieldByAccount.entries()))),
  })
}

export function addEstimatedYieldToExpenseStatuses(statuses: ExpenseLocationStatus[], summary: Pick<MonthSummary, 'yieldByWallet' | 'yieldByAccount'>) {
  return statuses.map((status): ExpenseLocationStatusWithYield => {
    const estimated_yield = status.location_type === 'wallet'
      ? summary.yieldByWallet.get(status.location_id) ?? 0
      : summary.yieldByAccount.get(status.location_id) ?? 0
    return { ...status, estimated_yield, available_with_yield: status.available_amount + estimated_yield }
  })
}
