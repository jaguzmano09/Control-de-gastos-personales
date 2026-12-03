const CURRENCIES = new Set(Intl.supportedValuesOf('currency'))

export function isSupportedCurrency(code: string): boolean {
  return code === 'USDC' || CURRENCIES.has(code)
}

export function formatMoney(amount: number, code: string): string {
  if (!CURRENCIES.has(code)) {
    return `${amount.toLocaleString('es-CO', { maximumFractionDigits: 6 })} ${code}`
  }
  return amount.toLocaleString('es-CO', {
    style: 'currency',
    currency: code,
    minimumFractionDigits: code === 'COP' ? 0 : undefined,
    maximumFractionDigits: 6,
  })
}

export function effectiveExchangeRate(sourceAmount: number, destinationAmount: number): number | null {
  if (!Number.isFinite(sourceAmount) || !Number.isFinite(destinationAmount) || sourceAmount <= 0 || destinationAmount <= 0) return null
  return destinationAmount / sourceAmount
}

export function formatExchangeRate(rate: number, sourceCurrency: string, destinationCurrency: string): string {
  return `1 ${sourceCurrency} = ${rate.toLocaleString('es-CO', { maximumFractionDigits: 8 })} ${destinationCurrency}`
}
