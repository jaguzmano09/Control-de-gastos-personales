export type CopReferenceRate = {
  currencyCode: string
  rateToCop: number
  rateDate: string
  source: 'cop' | 'frankfurter_reference' | 'manual'
}

export type CopReferenceRates = Record<string, CopReferenceRate>

type FrankfurterRateRow = { date?: unknown; base?: unknown; quote?: unknown; rate?: unknown }

const API_URL = 'https://api.frankfurter.dev/v2/rates'

export async function getDailyCopReferenceRates(currencyCodes: string[], requestedDate?: string): Promise<CopReferenceRates> {
  const codes = Array.from(new Set(currencyCodes.map((code) => code.trim().toUpperCase())))
    .filter((code) => /^[A-Z]{3,5}$/.test(code) && code !== 'COP')
    .slice(0, 10)
  const rates: CopReferenceRates = {
    COP: { currencyCode: 'COP', rateToCop: 1, rateDate: requestedDate ?? new Date().toISOString().slice(0, 10), source: 'frankfurter_reference' },
  }
  if (codes.length === 0) return rates

  const date = requestedDate && /^\d{4}-\d{2}-\d{2}$/.test(requestedDate) ? requestedDate : undefined
  const today = new Date().toISOString().slice(0, 10)
  const query = new URLSearchParams({ base: 'USD', quotes: Array.from(new Set(['COP', ...codes])).join(',') })
  if (date && date <= today) query.set('date', date)

  try {
    const response = await fetch(`${API_URL}?${query.toString()}`, {
      next: { revalidate: 3600 },
      signal: AbortSignal.timeout(5000),
      headers: { accept: 'application/json' },
    })
    if (!response.ok) return rates
    const rows = await response.json() as FrankfurterRateRow[]
    if (!Array.isArray(rows)) return rates
    const usdQuotes = new Map<string, { rate: number; date: string }>()
    for (const row of rows) {
      if (typeof row.quote !== 'string' || typeof row.rate !== 'number' || !Number.isFinite(row.rate) || row.rate <= 0 || typeof row.date !== 'string') continue
      usdQuotes.set(row.quote.toUpperCase(), { rate: row.rate, date: row.date })
    }
    const usdToCop = usdQuotes.get('COP')
    if (!usdToCop) return rates
    rates.USD = { currencyCode: 'USD', rateToCop: usdToCop.rate, rateDate: usdToCop.date, source: 'frankfurter_reference' }
    for (const code of codes) {
      if (code === 'USD') continue
      const usdToCurrency = usdQuotes.get(code)
      if (!usdToCurrency) continue
      const rateDate = usdToCop.date < usdToCurrency.date ? usdToCop.date : usdToCurrency.date
      rates[code] = {
        currencyCode: code,
        rateToCop: usdToCop.rate / usdToCurrency.rate,
        rateDate,
        source: 'frankfurter_reference',
      }
    }
  } catch {
    return rates
  }
  return rates
}
