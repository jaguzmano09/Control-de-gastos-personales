import { strict as assert } from 'node:assert'
import { test } from 'node:test'
import { applyTransferDelta, getTransferLocationError } from './transfer.ts'
import { effectiveExchangeRate, formatExchangeRate, isSupportedCurrency } from './currency.ts'

test('transfer conserves the total across two accounts and their allocations', () => {
  const accounts = new Map([['a', 20000], ['b', 15000]])
  const allocations = new Map([['category-a', 20000], ['category-b', 15000]])

  applyTransferDelta(accounts, 'a', 'b', 5000)
  applyTransferDelta(allocations, 'category-a', 'category-b', 5000)

  assert.deepEqual(Array.from(accounts.values()), [15000, 20000])
  assert.deepEqual(Array.from(allocations.values()), [15000, 20000])
  assert.equal(Array.from(accounts.values()).reduce((sum, value) => sum + value), 35000)
  assert.equal(Array.from(allocations.values()).reduce((sum, value) => sum + value), 35000)
})

test('transfer between pockets in one account keeps the account and category totals', () => {
  const pockets = new Map([['travel', 12000], ['daily', 8000]])
  const category = new Map([['same-category', 20000]])

  applyTransferDelta(pockets, 'travel', 'daily', 3000)
  applyTransferDelta(category, 'same-category', 'same-category', 3000)

  assert.deepEqual(Array.from(pockets.values()), [9000, 11000])
  assert.equal(Array.from(pockets.values()).reduce((sum, value) => sum + value), 20000)
  assert.equal(category.get('same-category'), 20000)
})

test('transfer requires distinct fully selected locations', () => {
  const pocketed = { accountId: 'a', walletId: 'travel', hasWallets: true }
  assert.match(getTransferLocationError(pocketed, pocketed) ?? '', /diferentes/)
  assert.match(getTransferLocationError(pocketed, { accountId: 'a', hasWallets: true }) ?? '', /destino/)
  assert.equal(getTransferLocationError(pocketed, { accountId: 'a', walletId: 'daily', hasWallets: true }), null)
})

test('currency conversion applies the actual debit and credit to separate currency ledgers', () => {
  const usdcAccounts = new Map([['airtm', 120]])
  const copAccounts = new Map([['bank', 150000]])
  const usdcAllocations = new Map([['work', 120]])
  const copAllocations = new Map([['daily', 150000]])

  applyTransferDelta(usdcAccounts, 'airtm', null, 100)
  applyTransferDelta(copAccounts, null, 'bank', 100, 390000)
  applyTransferDelta(usdcAllocations, 'work', null, 100)
  applyTransferDelta(copAllocations, null, 'daily', 100, 390000)

  assert.equal(usdcAccounts.get('airtm'), 20)
  assert.equal(copAccounts.get('bank'), 540000)
  assert.equal(usdcAllocations.get('work'), 20)
  assert.equal(copAllocations.get('daily'), 540000)
  assert.equal(effectiveExchangeRate(100, 390000), 3900)
  assert.equal(formatExchangeRate(3900, 'USDC', 'COP'), '1 USDC = 3.900 COP')
})

test('currency validation rejects unknown units and invalid conversion amounts', () => {
  assert.equal(isSupportedCurrency('COP'), true)
  assert.equal(isSupportedCurrency('USD'), true)
  assert.equal(isSupportedCurrency('USDC'), true)
  assert.equal(isSupportedCurrency('FAKE'), false)
  assert.equal(effectiveExchangeRate(0, 390000), null)
  assert.equal(effectiveExchangeRate(100, Number.POSITIVE_INFINITY), null)
})
