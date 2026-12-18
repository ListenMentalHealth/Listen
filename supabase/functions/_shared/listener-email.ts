import type { SupabaseClient } from 'npm:@supabase/supabase-js@2'
import { appUrl, db } from './clients.ts'

const escapeHtml = (value: string) => value.replace(/[&<>"']/g, character =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[character] || character)

export async function notifyListenerBooking(bookingId: string, client: SupabaseClient = db()): Promise<boolean> {
  const key = Deno.env.get('BREVO_API_KEY')
  if (!key) {
    console.warn('Listener booking email is queued; BREVO_API_KEY is not configured')
    return false
  }

  const { data: claimed, error: claimError } = await client.from('listener_booking_email_outbox')
    .update({ status: 'sending', claimed_at: new Date().toISOString(), last_error: null })
    .eq('booking_id', bookingId).eq('status', 'pending').select('booking_id').maybeSingle()
  if (claimError) throw claimError
  if (!claimed) return false

  let acceptedByBrevo = false
  try {
    const { data: booking, error: bookingError } = await client.from('appointments')
      .select('id,listener_id,starts_at,ends_at').eq('id', bookingId).eq('status', 'confirmed').single()
    if (bookingError || !booking) throw bookingError || new Error('Confirmed booking not found')

    const { data: account, error: accountError } = await client.from('listener_accounts')
      .select('user_id').eq('listener_id', booking.listener_id).maybeSingle()
    if (accountError) throw accountError
    if (!account) {
      await client.from('listener_booking_email_outbox').update({ status: 'skipped', last_error: 'Listener account is no longer linked' }).eq('booking_id', bookingId)
      return false
    }

    const { data: auth, error: authError } = await client.auth.admin.getUserById(account.user_id)
    if (authError || !auth.user?.email) throw authError || new Error('Listener email not found')
    const { data: listener, error: listenerError } = await client.from('listeners')
      .select('name').eq('id', booking.listener_id).single()
    if (listenerError) throw listenerError

    const when = new Intl.DateTimeFormat('en-AU', {
      timeZone: 'Australia/Sydney', weekday: 'long', day: 'numeric', month: 'long',
      year: 'numeric', hour: 'numeric', minute: '2-digit', timeZoneName: 'short',
    }).format(new Date(booking.starts_at))
    const minutes = Math.round((Date.parse(booking.ends_at) - Date.parse(booking.starts_at)) / 60000)
    const dashboard = appUrl() + '/listener'
    const greeting = listener.name ? 'Hi ' + listener.name + ',' : 'Hello,'
    const htmlContent = '<!doctype html><html><body style="margin:0;padding:28px;background:#f4f8fc;font-family:Arial,sans-serif;color:#243d64">' +
      '<div style="max-width:560px;margin:auto;padding:32px;background:#fff;border:1px solid #d7e5f1;border-radius:16px">' +
      '<p style="margin:0 0 20px;color:#31568f;font-size:13px;font-weight:bold;letter-spacing:1px">LISTEN MENTAL HEALTH</p>' +
      '<h1 style="margin:0 0 16px;color:#173d78;font-size:27px">New session confirmed</h1>' +
      '<p>' + escapeHtml(greeting) + '</p><p>A new listening session has been booked with you.</p>' +
      '<p style="padding:16px;background:#edf5fb;border-radius:10px"><strong>When:</strong> ' + escapeHtml(when) +
      '<br><strong>Duration:</strong> ' + minutes + ' minutes</p>' +
      '<p><a href="' + escapeHtml(dashboard) + '" style="display:inline-block;padding:12px 18px;border-radius:9px;background:#173d78;color:#fff;text-decoration:none;font-weight:bold">View your listener dashboard</a></p>' +
      '<p style="margin:24px 0 0;color:#637892;font-size:13px">You can see the booking details after signing in.</p></div></body></html>'

    const response = await fetch('https://api.brevo.com/v3/smtp/email', {
      method: 'POST',
      headers: { 'api-key': key, 'Content-Type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({
        sender: { name: 'Listen Mental Health', email: 'no-reply@listenmentalhealth.com' },
        to: [{ email: auth.user.email }],
        subject: 'New listening session confirmed',
        htmlContent,
      }),
    })
    if (!response.ok) throw new Error('Brevo returned HTTP ' + response.status)
    acceptedByBrevo = true
    const result = await response.json() as { messageId?: string }
    const { error: sentError } = await client.from('listener_booking_email_outbox')
      .update({ status: 'sent', sent_at: new Date().toISOString(), provider_message_id: result.messageId || null })
      .eq('booking_id', bookingId).eq('status', 'sending')
    if (sentError) throw sentError
    return true
  } catch (error) {
    const message = error instanceof Error ? error.message : 'Unknown email error'
    console.error('Listener booking email failed', bookingId, message)
    if (!acceptedByBrevo) await client.from('listener_booking_email_outbox')
      .update({ status: 'pending', last_error: message.slice(0, 500) })
      .eq('booking_id', bookingId).eq('status', 'sending')
    return false
  }
}




export async function retryPendingListenerEmails(client: SupabaseClient = db(), excludeBookingId?: string): Promise<void> {
  if (!Deno.env.get('BREVO_API_KEY')) return
  const { data, error } = await client.from('listener_booking_email_outbox')
    .select('booking_id').eq('status', 'pending').order('created_at').limit(10)
  if (error) { console.error('Could not load queued listener emails', error.message); return }
  for (const row of data || []) {
    if (row.booking_id !== excludeBookingId) await notifyListenerBooking(row.booking_id, client)
  }
}


