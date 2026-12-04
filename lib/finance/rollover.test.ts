import { strict as assert } from 'node:assert'
import { test } from 'node:test'
import { calculateAvailableBalance } from './available.ts'
import { calculateRollover } from './rollover.ts'

test('a conversion carries each endpoint remainder in its own currency', () => {
  const sourceUsdc = calculateRollover({ funded: 120, spent: 0, savingsNet: 0, transferIn: 0, transferOut: 100 })
  const destinationCop = calculateRollover({ funded: 150000, spent: 50000, savingsNet: 0, transferIn: 390000, transferOut: 0 })

  assert.equal(sourceUsdc, 20)
  assert.equal(destinationCop, 490000)
})

test('overspending carries the exact deficit into the next month', () => {
  assert.equal(calculateRollover({ funded: 100000, spent: 120000, savingsNet: 0, transferIn: 0, transferOut: 0 }), -20000)
})

test('the carried amount uses the same two-decimal precision as the stored budget', () => {
  assert.equal(calculateRollover({ funded: 0.3, spent: 0.1 }), 0.2)
  assert.equal(calculateRollover({ funded: 0.1, spent: 0.3 }), -0.2)
})

test('the carried amount matches available including savings, net transfers, and estimated yield', () => {
  const available = calculateAvailableBalance({
    funded: 300000,
    spent: 100000,
    savingsNet: 25000,
    transferIn: 50000,
    transferOut: 20000,
    yieldAmount: 1200,
  })

  assert.equal(available, 256200)
  assert.equal(calculateRollover({
    funded: 300000,
    spent: 100000,
    savingsNet: 25000,
    transferIn: 50000,
    transferOut: 20000,
    yieldAmount: 1200,
  }), available)
})
