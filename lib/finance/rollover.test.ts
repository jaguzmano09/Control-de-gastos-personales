import { strict as assert } from 'node:assert'
import { test } from 'node:test'
import { calculateAvailableBalance } from './available.ts'
import { positiveRollover } from './rollover.ts'

test('a conversion carries each endpoint remainder in its own currency', () => {
  const sourceUsdc = positiveRollover({ funded: 120, spent: 0, savingsNet: 0, transferIn: 0, transferOut: 100 })
  const destinationCop = positiveRollover({ funded: 150000, spent: 50000, savingsNet: 0, transferIn: 390000, transferOut: 0 })

  assert.equal(sourceUsdc, 20)
  assert.equal(destinationCop, 490000)
})

test('overspending cannot create a negative carried allocation', () => {
  assert.equal(positiveRollover({ funded: 100000, spent: 120000, savingsNet: 0, transferIn: 0, transferOut: 0 }), 0)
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
  assert.equal(positiveRollover({
    funded: 300000,
    spent: 100000,
    savingsNet: 25000,
    transferIn: 50000,
    transferOut: 20000,
    yieldAmount: 1200,
  }), available)
})
