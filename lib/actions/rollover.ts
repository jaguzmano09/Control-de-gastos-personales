'use server'

import { revalidatePath } from 'next/cache'
import { createClient } from '@/lib/supabase/server'

export async function assignRolloverCategory(formData: FormData) {
  const supabase = await createClient()
  const reviewId = formData.get('review_id') as string
  const categoryId = formData.get('category_id') as string
  if (!reviewId || !categoryId) throw new Error('Faltan datos para asignar la categoría')

  const { data: { user } } = await supabase.auth.getUser()
  if (!user) throw new Error('No autenticado')

  const { error } = await supabase.rpc('assign_rollover_category', {
    p_review_id: reviewId,
    p_category_id: categoryId,
  })
  if (error) throw error

  revalidatePath('/revision')
  revalidatePath('/')
  revalidatePath('/presupuestos/categorias')
}
