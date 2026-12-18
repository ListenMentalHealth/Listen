import { allowedOrigin, cors, db, json, settle, stripe } from '../_shared/clients.ts'

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i

Deno.serve(async request => {
  const origin = request.headers.get('origin')
  const respond = (body: unknown, status = 200) => json(body, status, origin)

  if (request.method === 'OPTIONS') return new Response(null, { headers: cors(origin) })
  if (request.method !== 'POST') return respond({ error: 'Method not allowed' }, 405)

  try {
    if (!allowedOrigin(origin)) return respond({ error: 'Origin not allowed' }, 403)

    const token = request.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
    if (!token) return respond({ error: 'Please sign in first' }, 401)

    const client = db()
    const { data: { user }, error: authError } = await client.auth.getUser(token)
    if (authError || !user) return respond({ error: 'Please sign in first' }, 401)

    const body = await request.json().catch(() => null)
    if (!body || typeof body.booking_id !== 'string' || !uuid.test(body.booking_id)) {
      return respond({ error: 'Choose a valid booking' }, 400)
    }

    const { data: booking, error: bookingError } = await client.from('appointments')
      .select('id,status,stripe_session_id')
      .eq('id', body.booking_id)
      .eq('user_id', user.id)
      .maybeSingle()
    if (bookingError) throw bookingError
    if (!booking) return respond({ error: 'Booking not found' }, 404)
    if (booking.status === 'confirmed') {
      return respond({ error: 'This booking has already been paid. Please contact support if you need to cancel.' }, 409)
    }
    if (booking.status === 'expired') return respond({ cancelled: true })

    if (booking.stripe_session_id) {
      const payments = stripe()
      let checkout = await payments.checkout.sessions.retrieve(booking.stripe_session_id)
      if (checkout.payment_status === 'paid') {
        await settle(checkout, client)
        return respond({ error: 'Payment has already completed. Please contact support if you need to cancel.' }, 409)
      }
      if (checkout.status === 'open') checkout = await payments.checkout.sessions.expire(checkout.id)
      await settle(checkout, client)
    } else {
      const { error: updateError } = await client.from('appointments')
        .update({ status: 'expired' })
        .eq('id', booking.id)
        .eq('status', 'pending')
      if (updateError) throw updateError
    }

    return respond({ cancelled: true })
  } catch (error) {
    console.error('cancel-checkout failed', error)
    return respond({ error: 'Booking could not be cancelled. Please try again or contact support.' }, 500)
  }
})
