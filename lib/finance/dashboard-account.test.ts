import { strict as assert } from 'node:assert'
import { test } from 'node:test'
import { calculateAvailableBalance } from './available.ts'
import { getDashboardAccountAmounts } from './dashboard-account.ts'

test('account card uses the same balance as the financial summary, including savings and transfers', () => {
  const balance = calculateAvailableBalance({ funded: 300000, spent: 100000, savingsNet: 25000, transferIn: 50000, transferOut: 20000, yieldAmount: 1200 })
  assert.deepEqual(getDashboardAccountAmounts({ balance, outflow: 100000 }), { balance: 256200, outflow: 100000, beforeOutflow: 356200 })
})

test('account card preserves withdrawals and negative balances', () => {
  const balance = calculateAvailableBalance({ funded: 10000, spent: 20000, savingsNet: -5000, transferOut: 1000 })
  assert.deepEqual(getDashboardAccountAmounts({ balance, outflow: 20000 }), { balance: -16000, outflow: 20000, beforeOutflow: 4000 })
})
