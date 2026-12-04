import { calculateAvailableBalance, type AvailableBalanceInput } from './available.ts'

export type RolloverInput = AvailableBalanceInput

export function calculateRollover({
  funded,
  spent,
  savingsNet = 0,
  transferIn,
  transferOut,
  yieldAmount = 0,
}: RolloverInput): number {
  const available = calculateAvailableBalance({ funded, spent, savingsNet, transferIn, transferOut, yieldAmount })
  const cents = Math.round(available * 100)
  return cents === 0 ? 0 : cents / 100
}
