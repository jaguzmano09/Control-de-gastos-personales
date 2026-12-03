'use client'

import { useEffect, useState } from 'react'
import type { CopReferenceRates } from '@/lib/finance/exchange-rates'

type RateState = { value: string; date: string; source: 'cop' | 'frankfurter_reference' | 'manual' }

export function useCopReferenceRates(currencies: string[], date: string, initialRates: CopReferenceRates) {
  const currenciesKey = Array.from(new Set(currencies.filter((currency) => currency !== 'COP'))).sort().join(',')
  const [rates, setRates] = useState<Record<string, RateState>>(() => Object.fromEntries(
    Object.values(initialRates).map((rate) => [rate.currencyCode, { value: String(rate.rateToCop), date: rate.rateDate, source: rate.source }]),
  ))
  const [referenceRates, setReferenceRates] = useState<Record<string, RateState>>(() => Object.fromEntries(
    Object.values(initialRates).map((rate) => [rate.currencyCode, { value: String(rate.rateToCop), date: rate.rateDate, source: rate.source }]),
  ))

  useEffect(() => {
    setRates((current) => Object.fromEntries(Object.entries(current).map(([currency, rate]) => [
      currency,
      rate.source === 'manual' ? { ...rate, date } : rate,
    ])))
  }, [date])

  useEffect(() => {
    if (!currenciesKey) return
    let active = true
    const params = new URLSearchParams({ currencies: currenciesKey, date })
    fetch(`/api/currency-rates?${params.toString()}`, { cache: 'no-store' })
      .then((response) => response.ok ? response.json() : null)
      .then((payload: { rates?: CopReferenceRates } | null) => {
        if (!active || !payload?.rates) return
        setReferenceRates((current) => ({
          ...current,
          ...Object.fromEntries(Object.values(payload.rates!).map((rate) => [rate.currencyCode, { value: String(rate.rateToCop), date: rate.rateDate, source: rate.source }])),
        }))
        setRates((current) => {
          const next = { ...current }
          for (const rate of Object.values(payload.rates!)) {
            if (next[rate.currencyCode]?.source === 'manual') continue
            next[rate.currencyCode] = { value: String(rate.rateToCop), date: rate.rateDate, source: rate.source }
          }
          return next
        })
      })
      .catch(() => undefined)
    return () => { active = false }
  }, [currenciesKey, date])

  function update(currency: string, value: string, source: 'manual' | 'frankfurter_reference') {
    setRates((current) => ({ ...current, [currency]: { value, date, source } }))
  }

  function reset(currency: string) {
    const reference = referenceRates[currency]
    if (reference) setRates((current) => ({ ...current, [currency]: reference }))
  }

  return { rates, referenceRates, update, reset }
}
