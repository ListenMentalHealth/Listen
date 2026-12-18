import { allowedOrigin, cors, db, json, settle, stripe } from '../_shared/clients.ts'

Deno.serve(async (request) => {
  const origin = request.headers.get('origin')
  const respond = (body: unknown, status = 200) => json(body, status, origin)
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors(origin) })
  if (request.method !== 'POST') return respond({ error: 'Method not allowed' }, 405)

  try {
    if (!allowedOrigin(origin)) return respond({ error: 'Origin not allowed' }, 403)
    const token = request.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
    if (!token) return respond({ error: 'Please sign in first' }, 401)

    const body = await request.json().catch(() => ({})) as { session_id?: unknown }
    const requestedSession = typeof body.session_id === 'string' && /^cs_[A-Za-z0-9_]+$/.test(body.session_id) ? body.session_id : ''
    const client = db()
    const { data: { user }, error: authError } = await client.auth.getUser(token)
    if (authError || !user) return respond({ error: 'Please sign in first' }, 401)

    let orderQuery = client.from('bundle_orders')
      .select('id,stripe_session_id,status,session_count')
      .eq('user_id', user.id)
    orderQuery = requestedSession
      ? orderQuery.eq('stripe_session_id', requestedSession)
      : orderQuery.order('created_at', { ascending: false }).limit(1)
    const { data: orders, error: orderError } = await orderQuery
    if (orderError) throw orderError

    const order = orders?.[0]
    if (order?.stripe_session_id) {
      const checkout = await stripe().checkout.sessions.retrieve(order.stripe_session_id)
      if (checkout.metadata?.bundle_order_id !== order.id || checkout.client_reference_id !== order.id) {
        throw new Error('Bundle checkout ownership could not be verified')
      }
      await settle(checkout, client)
    }

    const { data: balance, error: balanceError } = await client.from('session_credit_balances')
      .select('standard_credits')
      .eq('user_id', user.id)
      .maybeSingle()
    if (balanceError) throw balanceError

    if (!order) return respond({ status: 'paid', standard_credits: balance?.standard_credits || 0, added_credits: 0, order_id: null })
    if (!order.stripe_session_id) return respond({ status: 'pending', standard_credits: balance?.standard_credits || 0 })

    const { data: updated, error: updatedError } = await client.from('bundle_orders')
      .select('status')
      .eq('id', order.id)
      .single()
    if (updatedError) throw updatedError
    return respond({ status: updated.status, standard_credits: balance?.standard_credits || 0,
      added_credits: updated.status === 'paid' ? order.session_count : 0, order_id: order.id })
  } catch (error) {
    console.error('Bundle reconciliation failed', error instanceof Error ? error.message : 'Backend error')
    return respond({ error: 'Your bundle payment could not be confirmed yet. Please try again.' }, 500)
  }
})
