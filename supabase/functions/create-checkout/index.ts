import { allowedOrigin, appUrl, cors, db, json, settle, stripe, stripePriceData } from '../_shared/clients.ts'

Deno.serve(async (request) => {
  const origin = request.headers.get('origin')
  const respond = (body: unknown, status = 200) => json(body, status, origin)
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors(origin) })
  if (request.method !== 'POST') return respond({ error: 'Method not allowed' }, 405)
  try {
    if (!allowedOrigin(origin)) return respond({ error: 'Origin not allowed' }, 403)
    const returnOrigin = origin || appUrl()
    const client = db()
    const token = request.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
    if (!token) return respond({ error: 'Please sign in first' }, 401)
    const { data: { user }, error: authError } = await client.auth.getUser(token)
    const emailVerificationRequired = Deno.env.get('REQUIRE_EMAIL_VERIFICATION') === 'true'
    if (authError || !user || !user.email || (emailVerificationRequired && !user.email_confirmed_at)) {
      return respond({ error: emailVerificationRequired ? 'Please sign in with a verified email address' : 'Please sign in first' }, 401)
    }
    const { data: profile, error: profileError } = await client.from('profiles').select('contact_email').eq('id', user.id).maybeSingle()
    if (profileError) throw profileError
    if (!profile?.contact_email || profile.contact_email.toLowerCase() !== user.email.toLowerCase()) return respond({ error: 'Complete your contact details with your account email first' }, 400)
    const body = await request.json().catch(() => null)
    if (!body || typeof body.slot_id !== 'string' || !/^[0-9a-f-]{36}$/i.test(body.slot_id)
      || (body.hold_token != null && (typeof body.hold_token !== 'string' || !/^[0-9a-f-]{36}$/i.test(body.hold_token)))
      || (body.rate_code != null && !['intro', 'standard', 'extended'].includes(body.rate_code))
    ) return respond({ error: 'Choose a valid appointment time and session length' }, 400)
    const payments = stripe()
    const { data: pending, error: pendingError } = await client.from('appointments').select('*').eq('user_id', user.id).eq('status', 'pending').maybeSingle()
    if (pendingError) throw pendingError
    if (pending?.stripe_session_id) {
      const previous = await payments.checkout.sessions.retrieve(pending.stripe_session_id)
      await settle(previous, client)
      if (previous.status === 'open') {
        if (pending.slot_id !== body.slot_id) return respond({ error: 'You have a pending checkout. Resume it from My appointments or wait for it to expire.' }, 409)
        return respond({ url: previous.url })
      }
      if (previous.payment_status === 'paid' && pending.slot_id === body.slot_id) return respond({ url: returnOrigin + '/booking-confirmation?booking_id=' + pending.id })
    }
    if (!body.hold_token) return respond({ error: 'Your hold has expired. Choose a time again.' }, 409)
    const { data: booking, error } = await client.rpc('reserve_appointment_with_rate', {
      p_user: user.id, p_slot: body.slot_id, p_hold_token: body.hold_token, p_rate_code: body.rate_code || null,
    })
    if (error) return respond({ error: error.message }, 409)
    if (Date.now() - Date.parse(booking.created_at) > 23 * 60 * 60 * 1000 && !booking.stripe_session_id) {
      return respond({ error: 'This pending checkout needs staff assistance. Please contact us.' }, 409)
    }
    const session = await payments.checkout.sessions.create({
      mode: 'payment', payment_method_types: ['card'], client_reference_id: booking.id,
      customer_email: user.email, metadata: { booking_id: booking.id },
      line_items: [{ quantity: 1, price_data: stripePriceData(
        booking.rate_code === 'intro' ? 'intro' : booking.rate_code === 'extended' ? 'extended' : 'standard',
        booking.rate_code === 'intro' ? 'Introductory chat' : booking.rate_code === 'extended' ? 'Extended support session' : 'Standard support session',
        booking.amount_cents,
      ) }],
      expires_at: Math.floor(Date.parse(booking.checkout_expires_at) / 1000),
      success_url: returnOrigin + '/booking-confirmation?booking_id=' + booking.id,
      cancel_url: returnOrigin + '/account?checkout=cancelled',
    }, { idempotencyKey: 'booking-' + booking.id })
    const { error: saveError } = await client.from('appointments').update({ stripe_session_id: session.id }).eq('id', booking.id)
    if (saveError) throw saveError
    await settle(session, client)
    if (session.status === 'expired') return respond({ error: 'Checkout expired. Please select an available time again.' }, 409)
    return respond({ url: session.url || returnOrigin + '/booking-confirmation?booking_id=' + booking.id })
  } catch (error) {
    console.error('Checkout failed', error instanceof Error ? error.message : 'Backend error')
    return respond({ error: 'Checkout could not be started. Retry the same appointment from My appointments, or contact us if the problem continues.' }, 500)
  }
})
