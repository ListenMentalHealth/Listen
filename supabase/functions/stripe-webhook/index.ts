import Stripe from 'npm:stripe@18'
import { settle, stripe } from '../_shared/clients.ts'
import { notifyListenerBooking, retryPendingListenerEmails } from '../_shared/listener-email.ts'

Deno.serve(async (request) => {
  if (request.method !== 'POST') return new Response('Method not allowed', { status: 405 })
  const signature = request.headers.get('stripe-signature')
  if (!signature) return new Response('Missing signature', { status: 400 })
  let event: Stripe.Event
  try {
    event = await stripe().webhooks.constructEventAsync(await request.text(), signature,
      Deno.env.get('STRIPE_WEBHOOK_SECRET')!, undefined, Stripe.createSubtleCryptoProvider())
  } catch { return new Response('Invalid signature', { status: 400 }) }
  try {
    if (['checkout.session.completed', 'checkout.session.expired', 'checkout.session.async_payment_succeeded'].includes(event.type)) {
      const session = event.data.object as Stripe.Checkout.Session
      await settle(session)
      if (session.metadata?.booking_id && session.payment_status === 'paid') {
        try {
          await notifyListenerBooking(session.metadata.booking_id)
          await retryPendingListenerEmails(undefined, session.metadata.booking_id)
        } catch (error) {
          console.error('Listener email could not be dispatched', error instanceof Error ? error.message : 'Unknown error')
        }
      }
    }
    return new Response('ok')
  } catch (error) {
    console.error('Webhook reconciliation failed', event.id, error instanceof Error ? error.message : 'Database error')
    return new Response('Retry required', { status: 500 })
  }
})



