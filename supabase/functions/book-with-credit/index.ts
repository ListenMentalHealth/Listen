import { createClient } from 'npm:@supabase/supabase-js@2'
import { allowedOrigin, cors, db, json } from '../_shared/clients.ts'
import { notifyListenerBooking, retryPendingListenerEmails } from '../_shared/listener-email.ts'

Deno.serve(async (request) => {
  const origin = request.headers.get('origin')
  const respond = (body: unknown, status = 200) => json(body, status, origin)
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors(origin) })
  if (request.method !== 'POST') return respond({ error: 'Method not allowed' }, 405)
  if (!allowedOrigin(origin)) return respond({ error: 'Origin not allowed' }, 403)

  const token = request.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
  if (!token) return respond({ error: 'Please sign in first' }, 401)
  const body = await request.json().catch(() => null) as { slot_id?: unknown; hold_token?: unknown } | null
  const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
  if (!body || typeof body.slot_id !== 'string' || !uuid.test(body.slot_id)
    || typeof body.hold_token !== 'string' || !uuid.test(body.hold_token)) {
    return respond({ error: 'Choose a valid appointment time' }, 400)
  }

  try {
    const admin = db()
    const { data: { user }, error: authError } = await admin.auth.getUser(token)
    if (authError || !user) return respond({ error: 'Please sign in first' }, 401)
    const scoped = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: 'Bearer ' + token } },
      auth: { persistSession: false, autoRefreshToken: false },
    })
    const { data: booking, error } = await scoped.rpc('book_appointment_with_credit', {
      p_slot: body.slot_id, p_hold_token: body.hold_token,
    })
    if (error) return respond({ error: error.message }, 409)
    try {
      await notifyListenerBooking(booking.id, admin)
      await retryPendingListenerEmails(admin, booking.id)
    } catch (error) {
      console.error('Listener email could not be dispatched', error instanceof Error ? error.message : 'Unknown error')
    }
    return respond({ booking })
  } catch (error) {
    console.error('Credit booking failed', error instanceof Error ? error.message : 'Backend error')
    return respond({ error: 'The appointment could not be booked. Please check My appointments before trying again.' }, 500)
  }
})


