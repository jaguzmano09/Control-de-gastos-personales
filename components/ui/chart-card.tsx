'use client'

import { Bar, BarChart, CartesianGrid, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts'

type ChartPoint = { name: string; value: number }

function formatCOP(value: number) {
  return value.toLocaleString('es-CO', { style: 'currency', currency: 'COP', maximumFractionDigits: 0 })
}

export default function ChartCard({ title, description, data }: { title: string; description: string; data: ChartPoint[] }) {
  return (
    <article className="panel min-w-0 p-5 sm:p-6">
      <h3 className="text-base font-semibold text-ledger-text">{title}</h3>
      <p className="mt-1 text-sm text-ledger-muted">{description}</p>
      {data.length === 0 ? (
        <p className="flex h-56 items-center justify-center text-center text-sm text-ledger-muted">No hay gastos confirmados en este periodo.</p>
      ) : (
        <>
          <div className="mt-5 h-56" aria-hidden="true">
            <ResponsiveContainer width="100%" height="100%">
              <BarChart data={data} margin={{ top: 8, right: 8, left: 4, bottom: 4 }}>
                <CartesianGrid vertical={false} stroke="#e5e7eb" strokeDasharray="3 3" />
                <XAxis dataKey="name" tick={{ fontSize: 11 }} tickLine={false} axisLine={false} minTickGap={18} />
                <YAxis width={55} tick={{ fontSize: 11 }} tickLine={false} axisLine={false} tickFormatter={(value: number) => new Intl.NumberFormat('es-CO', { notation: 'compact', maximumFractionDigits: 1 }).format(value)} />
                <Tooltip formatter={(value) => formatCOP(Number(value))} labelFormatter={(label) => String(label)} />
                <Bar dataKey="value" name="Gastos" fill="#38805a" radius={[4, 4, 0, 0]} maxBarSize={36} isAnimationActive={false} />
              </BarChart>
            </ResponsiveContainer>
          </div>
          <details className="mt-3 text-sm text-ledger-muted">
            <summary className="cursor-pointer text-ledger-green underline underline-offset-2">Ver datos del gráfico</summary>
            <dl className="mt-3 space-y-2">
              {data.map((item, index) => <div key={`${item.name}-${index}`} className="flex justify-between gap-4"><dt>{item.name}</dt><dd className="tabular-nums text-ledger-text">{formatCOP(item.value)}</dd></div>)}
            </dl>
          </details>
        </>
      )}
    </article>
  )
}
