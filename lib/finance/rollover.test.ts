import { strict as assert } from 'node:assert'
import { test } from 'node:test'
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
