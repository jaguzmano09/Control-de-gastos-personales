import { strict as assert } from 'node:assert'
import { test } from 'node:test'
import { summarizeDashboardExpenses } from './dashboard-charts.ts'

test('groups expenses by actual date and category without mixing currencies or other movement types', () => {
  const result = summarizeDashboardExpenses([
    { type: 'Gasto', amount: 100, occurred_at: '2026-02-02', account_id: 'cop', category_id: 'food' },
    { type: 'Gasto', amount: '50', occurred_at: '2026-02-02', account_id: 'cop', category_id: 'food' },
    { type: 'Gasto', amount: 20, occurred_at: '2026-02-05', account_id: 'cop', category_id: null },
    { type: 'Ingreso', amount: 500, occurred_at: '2026-02-05', account_id: 'cop', category_id: 'food' },
    { type: 'Gasto', amount: 30, occurred_at: '2026-02-05', account_id: 'usd', category_id: 'food' },
  ], new Set(['cop']))
  assert.deepEqual(Array.from(result.daily), [['2026-02-02', 150], ['2026-02-05', 20]])
  assert.deepEqual(Array.from(result.categories), [['food', 150], ['', 20]])
})

test('returns empty charts without matching expenses', () => {
  const result = summarizeDashboardExpenses([], new Set(['cop']))
  assert.equal(result.daily.size, 0)
  assert.equal(result.categories.size, 0)
})
