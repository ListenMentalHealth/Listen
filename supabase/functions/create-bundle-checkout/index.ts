import { allowedOrigin, appUrl, cors, db, json, settle, stripe, stripePriceData } from '../_shared/clients.ts'

Deno.serve(async (request) => {
  const origin = request.headers.get('origin')
  const respond = (body: unknown, status = 200) => json(body, status, origin)
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors(origin) })
  if (request.method !== 'POST') return respond({ error: 'Method not allowed' }, 405)
  try {
    if (!allowedOrigin(origin)) return respond({ error: 'Origin not allowed' }, 403)
    const body = await request.json().catch(() => null)
    if (!body || typeof body.product_code !== 'string' || !/^standard_[0-9]+$/.test(body.product_code)) return respond({ error: 'Choose a valid session bundle' }, 400)
    const token = request.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
    if (!token) return respond({ error: 'Please sign in first' }, 401)
    const client = db()
    const { data: { user }, error: authError } = await client.auth.getUser(token)
    if (authError || !user?.email) return respond({ error: 'Please sign in first' }, 401)
    const returnOrigin = origin && allowedOrigin(origin) ? origin : appUrl()
    const { data: order, error } = await client.rpc('create_bundle_order', { p_user: user.id, p_product: body.product_code })
    if (error) return respond({ error: error.message }, 409)
    const payments = stripe()
    if (order.stripe_session_id) {
      const previous = await payments.checkout.sessions.retrieve(order.stripe_session_id)
      await settle(previous, client)
      if (previous.status === 'open') return respond({ url: previous.url })
      if (previous.payment_status === 'paid') return respond({ url: returnOrigin + '/account?bundle=success' })
      return respond({ error: 'That bundle checkout expired. Refresh your account before trying again.' }, 409)
    }
    const session = await payments.checkout.sessions.create({
      mode: 'payment', payment_method_types: ['card'], client_reference_id: order.id,
      customer_email: user.email, metadata: { bundle_order_id: order.id },
      line_items: [{ quantity: 1, price_data: stripePriceData(
        order.product_code === 'standard_3' ? 'standard_3' : 'standard_5',
        order.session_count + ' standard peer-support sessions',
        order.amount_cents,
      ) }],
      expires_at: Math.floor(Date.parse(order.checkout_expires_at) / 1000),
      success_url: returnOrigin + '/account?bundle=success&bundle_session_id={CHECKOUT_SESSION_ID}',
      cancel_url: returnOrigin + '/account?bundle=cancelled',
    }, { idempotencyKey: 'bundle-' + order.id })
    const { error: saveError } = await client.from('bundle_orders').update({ stripe_session_id: session.id }).eq('id', order.id)
    if (saveError) throw saveError
    return respond({ url: session.url })
  } catch (error) {
    console.error('Bundle checkout failed', error instanceof Error ? error.message : 'Backend error')
    return respond({ error: 'Bundle checkout could not be started. Please try again.' }, 500)
  }
})
