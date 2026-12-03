'use client'

import { formatMoney } from '@/lib/finance/currency'

export function CopReferenceRateField({
  currencyCode,
  value,
  rateDate,
  rateSource,
  onChange,
  hasDailyReference,
  onUseDailyReference,
}: {
  currencyCode: string
  value: string
  rateDate: string
  rateSource: string
  onChange: (value: string, source: 'manual' | 'frankfurter_reference') => void
  hasDailyReference: boolean
  onUseDailyReference: () => void
}) {
  if (currencyCode === 'COP') return null
  const numericRate = Number(value)
  return (
    <div className="rounded-xl border border-sky-200 bg-sky-50/70 p-4">
      <label className="block text-sm font-medium text-ledger-text">
        Referencia en COP por 1 {currencyCode}
        <input
          type="number"
          min="0.000001"
          step="any"
          inputMode="decimal"
          value={value}
          onChange={(event) => onChange(event.target.value, 'manual')}
          className="input mt-1 w-full bg-white"
          aria-describedby={`rate-help-${currencyCode}`}
        />
      </label>
      <p id={`rate-help-${currencyCode}`} className="mt-2 text-xs leading-5 text-ledger-muted">
        {numericRate > 0
          ? `${formatMoney(numericRate, 'COP')} por 1 ${currencyCode} · ${rateSource === 'manual' ? 'Tasa manual' : 'Referencia diaria de Frankfurter'} · ${rateDate || 'fecha pendiente'}`
          : 'No hay una tasa diaria disponible. Ingresa la tasa COP que quieras usar.'}
        {' '}Esta referencia sirve para estimar el equivalente en COP; no altera el monto original ni la tasa efectiva de una transferencia.
      </p>
      {rateSource === 'manual' && hasDailyReference && <button type="button" onClick={onUseDailyReference} className="mt-2 text-xs font-medium text-ledger-green underline underline-offset-2">Volver a la referencia diaria</button>}
    </div>
  )
}
