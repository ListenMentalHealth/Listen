import { allowedOrigin, cors, json } from '../_shared/clients.ts'

const destination = 'listenaustraliaofficial@gmail.com'
const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
const allowedTopics = new Set(['General question', 'Choosing a session', 'Partnership', 'Feedback', 'Other'])
const escapeHtml = (value: string) => value.replace(/[&<>"']/g, character =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[character] || character)

function text(value: unknown, maxLength: number) {
  return typeof value === 'string' ? value.trim().slice(0, maxLength) : ''
}

Deno.serve(async request => {
  const origin = request.headers.get('origin')
  const respond = (body: unknown, status = 200) => json(body, status, origin)
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors(origin) })
  if (request.method !== 'POST') return respond({ error: 'Method not allowed' }, 405)

  try {
    if (!allowedOrigin(origin)) return respond({ error: 'Origin not allowed' }, 403)
    const body = await request.json().catch(() => null)
    if (!body || typeof body !== 'object') return respond({ error: 'Enter your contact details and message.' }, 400)

    const firstName = text(body.firstName, 80)
    const lastName = text(body.lastName, 80)
    const email = text(body.email, 254).toLowerCase()
    const phone = text(body.phone, 40)
    const topic = text(body.topic, 60)
    const message = text(body.message, 5000)

    if (!emailPattern.test(email)) return respond({ error: 'Enter a valid email address.' }, 400)
    if (!message) return respond({ error: 'Enter a message before sending.' }, 400)
    if (!allowedTopics.has(topic)) return respond({ error: 'Choose a valid topic.' }, 400)

    const key = Deno.env.get('BREVO_API_KEY')
    if (!key) throw new Error('BREVO_API_KEY is not configured')
    const fullName = [firstName, lastName].filter(Boolean).join(' ') || 'Website visitor'
    const htmlContent = '<!doctype html><html><body style="margin:0;padding:28px;background:#f4f8fc;font-family:Arial,sans-serif;color:#243d64">' +
      '<div style="max-width:620px;margin:auto;padding:32px;background:#fff;border:1px solid #d7e5f1;border-radius:16px">' +
      '<p style="margin:0 0 20px;color:#31568f;font-size:13px;font-weight:bold;letter-spacing:1px">LISTEN MENTAL HEALTH</p>' +
      '<h1 style="margin:0 0 22px;color:#173d78;font-size:27px">New website contact message</h1>' +
      '<p><strong>From:</strong> ' + escapeHtml(fullName) + '</p>' +
      '<p><strong>Email:</strong> <a href="mailto:' + escapeHtml(email) + '">' + escapeHtml(email) + '</a></p>' +
      (phone ? '<p><strong>Phone:</strong> ' + escapeHtml(phone) + '</p>' : '') +
      '<p><strong>Topic:</strong> ' + escapeHtml(topic) + '</p>' +
      '<div style="margin-top:22px;padding:18px;background:#edf5fb;border-radius:10px;white-space:pre-wrap">' + escapeHtml(message) + '</div>' +
      '</div></body></html>'

    const response = await fetch('https://api.brevo.com/v3/smtp/email', {
      method: 'POST',
      headers: { 'api-key': key, 'Content-Type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({
        sender: { name: 'Listen Mental Health', email: destination },
        to: [{ email: destination }],
        replyTo: { name: fullName, email },
        subject: `[Website contact] ${topic}`,
        htmlContent,
      }),
    })
    if (!response.ok) {
      console.error('Brevo contact message failed', response.status, await response.text())
      return respond({ error: 'Your message could not be sent. Please try again.', provider_status: response.status }, 502)
    }
    return respond({ sent: true })
  } catch (error) {
    console.error('contact-message failed', error)
    return respond({ error: 'Your message could not be sent. Please try again.' }, 500)
  }
})
