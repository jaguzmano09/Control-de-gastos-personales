import { NextResponse } from 'next/server'
import { createClient } from '@/lib/supabase/server'
import { getDailyCopReferenceRates } from '@/lib/finance/exchange-rates'
import { isSupportedCurrency } from '@/lib/finance/currency'

export async function GET(request: Request) {
  const supabase = await createClient()
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return NextResponse.json({ error: 'No autenticado' }, { status: 401, headers: { 'Cache-Control': 'private, no-store' } })

  const url = new URL(request.url)
  const date = url.searchParams.get('date') ?? undefined
  const codes = Array.from(new Set((url.searchParams.get('currencies') ?? '').split(',').map((code) => code.trim().toUpperCase()).filter(Boolean)))
  if ((date && !/^\d{4}-\d{2}-\d{2}$/.test(date)) || codes.length > 10 || codes.some((code) => !isSupportedCurrency(code))) {
    return NextResponse.json({ error: 'Consulta de moneda no válida' }, { status: 400, headers: { 'Cache-Control': 'private, no-store' } })
  }

  const rates = await getDailyCopReferenceRates(codes, date)
  return NextResponse.json({ rates }, { headers: { 'Cache-Control': 'private, no-store' } })
}
