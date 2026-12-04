type ChartTransaction = {
  type: string
  amount: number | string
  occurred_at: string
  account_id: string
  category_id: string | null
}

export function summarizeDashboardExpenses(transactions: ChartTransaction[], accountIds: Set<string>) {
  const daily = new Map<string, number>()
  const categories = new Map<string, number>()
  for (const transaction of transactions) {
    if (transaction.type !== 'Gasto' || !accountIds.has(transaction.account_id)) continue
    const amount = Number(transaction.amount)
    const date = transaction.occurred_at.slice(0, 10)
    daily.set(date, (daily.get(date) ?? 0) + amount)
    const category = transaction.category_id ?? ''
    categories.set(category, (categories.get(category) ?? 0) + amount)
  }
  return { daily, categories }
}
