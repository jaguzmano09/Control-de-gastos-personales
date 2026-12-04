export type AvailableBalanceInput = {
  funded: number
  spent: number
  savingsNet?: number
  transferIn?: number
  transferOut?: number
  yieldAmount?: number
}

/** Calculates the available amount at one account or pocket for a period. */
export function calculateAvailableBalance({
  funded,
  spent,
  savingsNet = 0,
  transferIn = 0,
  transferOut = 0,
  yieldAmount = 0,
}: AvailableBalanceInput) {
  return funded - spent + savingsNet + transferIn - transferOut + yieldAmount
}
