export function positiveRollover({
  funded,
  spent,
  savingsNet,
  transferIn,
  transferOut,
  yieldAmount = 0,
}: {
  funded: number
  spent: number
  savingsNet: number
  transferIn: number
  transferOut: number
  yieldAmount?: number
}): number {
  return Math.max(funded - spent + savingsNet + transferIn - transferOut + yieldAmount, 0)
}
