import { calculateAvailableBalance, type AvailableBalanceInput } from './available.ts'

export type RolloverInput = AvailableBalanceInput

export function positiveRollover({
  funded,
  spent,
  savingsNet = 0,
  transferIn,
  transferOut,
  yieldAmount = 0,
}: RolloverInput): number {
  return Math.max(calculateAvailableBalance({ funded, spent, savingsNet, transferIn, transferOut, yieldAmount }), 0)
}
