type AccountBalance = { balance: number; outflow: number }

export function getDashboardAccountAmounts(account: AccountBalance | undefined) {
  const balance = account?.balance ?? 0
  const outflow = account?.outflow ?? 0
  return { balance, outflow, beforeOutflow: balance + outflow }
}
