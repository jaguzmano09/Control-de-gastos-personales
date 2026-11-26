export function positiveRollover({
  funded,
  spent,
  savingsNet,
  transferIn,
  transferOut,
}: {
  funded: number
  spent: number
  savingsNet: number
  transferIn: number
  transferOut: number
}): number {
  return Math.max(funded - spent + savingsNet + transferIn - transferOut, 0)
}
