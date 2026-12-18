import { ArrowLeft, ArrowRight, CheckCircle2, LoaderCircle, LockKeyhole, X } from 'lucide-react'
import { useEffect, useState, type FormEvent } from 'react'
import { bookWithCredit, createCheckout, errorMessage, getSupabase, money, supabase, type BookingSelection, type Quote } from '../../lib/supabase'
import { wellbeingScore, wellbeingScoreLabel, type IntakeAnswers } from '../../lib/intake'
import { useSession } from '../../lib/useSession'
import DateOfBirthPicker from './DateOfBirthPicker'
import './DetailsPage.css'

export type CustomerDetails = {
  firstName: string; lastName: string; preferredName: string; dateOfBirth: string
  mobile: string; email: string; gender: 'male' | 'female' | 'other' | ''
}
type Props = { initialDetails: CustomerDetails; selection?: BookingSelection; answers: IntakeAnswers; onBack: () => void; onDetailsChange: (details: CustomerDetails) => void; onAccountReady?: () => void; resumeDraftToken?: string }
// Reserved for an optional second factor. Email remains the account identity.
const phoneVerificationEnabled = import.meta.env.VITE_ENABLE_PHONE_VERIFICATION === 'true'
// Verification is required by default. Set the flag to false only for a
// deliberate local testing session.
const emailVerificationRequired = import.meta.env.VITE_REQUIRE_EMAIL_VERIFICATION !== 'false'
const toInternational = (mobile: string) => '+61' + mobile.slice(1)
const toLocal = (phone: string) => phone.startsWith('+61') ? '0' + phone.slice(3) : phone
const adultCutoff = () => {
  const date = new Date()
  date.setHours(12, 0, 0, 0)
  date.setFullYear(date.getFullYear() - 18)
  return date
}

function DetailsPage({ initialDetails, selection, answers, onBack, onDetailsChange, onAccountReady, resumeDraftToken = '' }: Props) {
  const [details, setDetails] = useState(initialDetails)
  const { session, loading } = useSession()
  const [code, setCode] = useState('')
  const [pendingPhone, setPendingPhone] = useState('')
  const [password, setPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [signupPassword, setSignupPassword] = useState('')
  const [emailOtp, setEmailOtp] = useState('')
  const [displayQuote, setDisplayQuote] = useState(selection?.quote ?? null)
  const [accountMode, setAccountMode] = useState<'signup' | 'signin'>('signup')
  const [awaitingConfirmation, setAwaitingConfirmation] = useState(!!resumeDraftToken)
  const [signupDraftToken, setSignupDraftToken] = useState(resumeDraftToken)
  const [emailInUse, setEmailInUse] = useState(false)
  const [duplicateEmail, setDuplicateEmail] = useState('')
  const [accountCreatedThisVisit, setAccountCreatedThisVisit] = useState(false)
  const [acceptedTerms, setAcceptedTerms] = useState(false)
  const [currentTermsId, setCurrentTermsId] = useState('')
  const [message, setMessage] = useState('')
  const [checkoutError, setCheckoutError] = useState('')
  const [codeMessage, setCodeMessage] = useState('')
  const [busy, setBusy] = useState(false)
  const [retryUntil, setRetryUntil] = useState(0)
  const [retrySeconds, setRetrySeconds] = useState(0)
  const [holdSeconds, setHoldSeconds] = useState(selection ? 0 : 1)
  const [holdValid, setHoldValid] = useState(!selection)
  const [holdChecking, setHoldChecking] = useState(!!selection)
  useEffect(() => onDetailsChange(details), [details, onDetailsChange])
  useEffect(() => {
    if (session || accountMode !== 'signup') return
    let active = true
    void Promise.resolve(getSupabase().rpc('public_current_terms')).then(({ data, error }) => {
      if (error) throw error
      const id = (data as { id: string }[] | null)?.[0]?.id || ''
      if (!id) throw new Error('The current Terms and Conditions are unavailable. Please try again later.')
      if (active) setCurrentTermsId(id)
    }).catch(error => { if (active) { setCurrentTermsId(''); setMessage(errorMessage(error)) } })
    return () => { active = false }
  }, [accountMode, session])
  const verifiedPhone = session?.user.phone_confirmed_at ? toLocal(session.user.phone || '') : ''
  const activeVerifiedPhone = phoneVerificationEnabled ? verifiedPhone : ''
  const verifiedEmail = session?.user.email_confirmed_at ? session.user.email?.toLowerCase() : ''
  const signinOnly = !session && accountMode === 'signin'
  const duplicateEmailEntered = !session && emailInUse && details.email.trim().toLowerCase() === duplicateEmail
  const canEditNewPassword = accountMode === 'signup' && (!session || accountCreatedThisVisit)
  const passwordMismatch = canEditNewPassword && !!confirmPassword && password !== confirmPassword
  const holdTime = `${String(Math.floor(holdSeconds / 60)).padStart(2, '0')}:${String(holdSeconds % 60).padStart(2, '0')}`
  const visibleMessage = session && /email already exists|confirm your email|check your email/i.test(message) ? '' : message

  const newSignupDraftToken = () => {
    const bytes = crypto.getRandomValues(new Uint8Array(32))
    return Array.from(bytes, value => value.toString(16).padStart(2, '0')).join('')
  }

  useEffect(() => {
    if (!selection) return
    const tick = () => setHoldSeconds(Math.max(0, Math.ceil((Date.parse(selection.holdExpiresAt) - Date.now()) / 1000)))
    const initial = window.setTimeout(tick, 0)
    const timer = window.setInterval(tick, 1000)
    return () => { window.clearTimeout(initial); window.clearInterval(timer) }
  }, [selection])
  useEffect(() => {
    if (!selection) return
    if (Date.parse(selection.holdExpiresAt) <= Date.now()) return
    let active = true
    void Promise.resolve(getSupabase().rpc('claim_slot_hold', { p_slot: selection.slot.id, p_token: selection.holdToken })).then(({ data, error }) => {
      if (!active) return
      setHoldValid(!error && data === selection.holdExpiresAt)
      if (error) setMessage(errorMessage(error))
    }).catch(error => { if (active) { setHoldValid(false); setMessage(errorMessage(error)) } }).finally(() => { if (active) setHoldChecking(false) })
    return () => { active = false }
  }, [selection])
  useEffect(() => {
    if (!retryUntil) return
    const tick = () => setRetrySeconds(Math.max(0, Math.ceil((retryUntil - Date.now()) / 1000)))
    tick()
    const timer = window.setInterval(tick, 1000)
    return () => window.clearInterval(timer)
  }, [retryUntil])
  useEffect(() => {
    if (!session?.user.id || !selection) return
    let active = true
    void getSupabase().rpc('booking_quote', { p_rate_code: selection.quote.rate_code }).then(({ data, error }) => {
      if (active && !error && data) setDisplayQuote(data as Quote)
    })
    return () => { active = false }
  }, [session?.user.id, selection])
  useEffect(() => {
    if (!session?.user.id) return
    let active = true
    void getSupabase().from('profiles').select('first_name,last_name,preferred_name,date_of_birth,mobile,contact_email,gender').eq('id', session.user.id).maybeSingle().then(({ data }) => {
      if (!active || !data) return
      setDetails(current => ({
          firstName: current.firstName || data.first_name, lastName: current.lastName || data.last_name,
          preferredName: current.preferredName || data.preferred_name, dateOfBirth: current.dateOfBirth || data.date_of_birth,
          mobile: current.mobile || data.mobile, email: session.user.email || data.contact_email,
          gender: current.gender || data.gender || '',
      }))
    })
    return () => { active = false }
  }, [session?.user.id, session?.user.email, onDetailsChange])
  const backToBooking = async () => {
    if (selection) await getSupabase().rpc('release_slot_hold', { p_token: selection.holdToken })
    onBack()
  }
  const switchAccount = async () => {
    if (busy) return
    setBusy(true); setMessage(''); setCheckoutError('')
    try {
      const { error } = await getSupabase().auth.signOut({ scope: 'local' })
      if (error) throw error
      const emptyDetails: CustomerDetails = { firstName: '', lastName: '', preferredName: '', dateOfBirth: '', mobile: '', email: '', gender: '' }
      setDetails(emptyDetails)
      setAccountMode('signin'); setPassword(''); setConfirmPassword(''); setSignupPassword(''); setAwaitingConfirmation(false); setEmailInUse(false); setDuplicateEmail(''); setAccountCreatedThisVisit(false)
    } catch (error) { setMessage(errorMessage(error)) }
    finally { setBusy(false) }
  }
  const update = (field: keyof CustomerDetails, value: string) => {
    if (field === 'email' && emailInUse && value.trim().toLowerCase() !== duplicateEmail) {
      setEmailInUse(false); setDuplicateEmail(''); setMessage('')
    }
    setDetails(current => ({ ...current, [field]: value }))
  }

  const sendCode = async () => {
    if (!phoneVerificationEnabled || !session || busy || retrySeconds > 0 || verifiedPhone) return
    if (!/^04\d{8}$/.test(activeVerifiedPhone || details.mobile)) { setMessage('Enter a 10-digit Australian mobile number starting with 04.'); return }
    setBusy(true); setMessage(''); setCodeMessage('')
    const phone = toInternational(details.mobile)
    try {
      const client = getSupabase()
      const { error } = await client.auth.updateUser({ phone })
      if (error) throw error
      setPendingPhone(phone); setCode('')
      setRetryUntil(Date.now() + 60_000)
      setCodeMessage('We sent a verification code to ' + details.mobile + '.')
    } catch (error) {
      if ((error as { status?: number }).status === 429) setRetryUntil(Date.now() + 60_000)
      setMessage(errorMessage(error))
    } finally { setBusy(false) }
  }
  const verifyCode = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!pendingPhone || busy) return
    setBusy(true); setCodeMessage('')
    try {
      const { data, error } = await getSupabase().auth.verifyOtp({ phone: pendingPhone, token: code, type: 'phone_change' })
      if (error) throw error
      if (!data.user?.phone_confirmed_at || data.user.phone !== pendingPhone) throw new Error('The number could not be verified. Please try again.')
      setDetails(current => ({ ...current, mobile: toLocal(pendingPhone) }))
      setPendingPhone(''); setCode(''); setMessage('Mobile number verified and locked to your account.')
    } catch (error) { setCodeMessage(errorMessage(error)) }
    finally { setBusy(false) }
  }
  const verifyEmailCode = async () => {
    if (busy || emailOtp.length < 6) return
    setBusy(true); setMessage(''); setCheckoutError('')
    try {
      const email = details.email.trim().toLowerCase()
      const { data, error } = await getSupabase().auth.verifyOtp({ email, token: emailOtp, type: 'email' })
      if (error) throw error
      if (!data.session || !data.user?.email_confirmed_at) throw new Error('We could not verify that code. Please request a new code and try again.')
      setAwaitingConfirmation(false); setEmailOtp(''); setAccountCreatedThisVisit(true)
      setMessage('')
    } catch (error) { setMessage(errorMessage(error)) }
    finally { setBusy(false) }
  }
  const resendEmailCode = async () => {
    if (busy || retrySeconds > 0) return
    setBusy(true); setMessage('')
    try {
      const email = details.email.trim().toLowerCase()
      const client = getSupabase()
      if (signupDraftToken) {
        const { error: draftError } = await client.rpc('create_signup_draft', {
          p_token: signupDraftToken,
          p_email: email,
          p_payload: { version: 1, answers, customerDetails: { ...details, email } },
        })
        if (draftError) throw new Error('We could not securely refresh your signup progress. Please try again.')
      }
      const { error } = await client.auth.resend({ type: 'signup', email, options: { emailRedirectTo: window.location.origin + '/get-matched' } })
      if (error) throw error
      setRetryUntil(Date.now() + 60_000)
      setMessage('A new verification code has been sent to your email.')
    } catch (error) { setMessage(errorMessage(error)) }
    finally { setBusy(false) }
  }
  const changePendingEmail = () => {
    if (signupDraftToken) void getSupabase().rpc('delete_signup_draft', { p_token: signupDraftToken })
    setAwaitingConfirmation(false)
    setSignupDraftToken('')
    setEmailOtp('')
    setRetryUntil(0)
    setEmailInUse(false)
    setDuplicateEmail('')
    setMessage('Enter the new email address, then choose “Create account and continue” to send its first verification code.')
  }
  const submit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (busy || loading || (!session && retrySeconds > 0) || (selection && (holdSeconds <= 0 || !holdValid || holdChecking)) || (!session && accountMode === 'signup' && awaitingConfirmation)) return
    if (!session && accountMode === 'signup' && (!acceptedTerms || !currentTermsId)) { setMessage(currentTermsId ? 'Please agree to the Terms and Conditions before creating your account.' : 'The current Terms and Conditions are still loading. Please try again shortly.'); return }
    const email = (session?.user.email ?? details.email).trim().toLowerCase()
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/i.test(email)) { setMessage('Enter a valid email address, such as name@university.edu.au.'); return }
    if (!session && accountMode === 'signup' && emailInUse && email === duplicateEmail) {
      setMessage('Email already exists. Try signing in, or enter a different email to create a new account.')
      return
    }
    if (canEditNewPassword && password !== confirmPassword) {
      return
    }
    if (session || accountMode === 'signup') {
      if (!/^04\d{8}$/.test(activeVerifiedPhone || details.mobile)) { setMessage('Enter a 10-digit Australian mobile number starting with 04.'); return }
      const eighteenthBirthday = new Date(details.dateOfBirth + 'T00:00:00')
      eighteenthBirthday.setFullYear(eighteenthBirthday.getFullYear() + 18)
      if (!details.dateOfBirth || eighteenthBirthday > new Date()) { setMessage('You must be at least 18 to book a session.'); return }
    }
    setBusy(true); setMessage(''); setCheckoutError('')
    let openingCheckout = false
    try {
      const client = getSupabase()
      if (!session) {
        const { data: currentAuth, error: currentAuthError } = await client.auth.getSession()
        if (currentAuthError) throw currentAuthError
        if (currentAuth.session) {
          setMessage('You are already signed in. Continue with this account or choose “Use another account”.')
          return
        }
        if (accountMode === 'signup') {
          const draftToken = signupDraftToken || newSignupDraftToken()
          const { error: draftError } = await client.rpc('create_signup_draft', {
            p_token: draftToken,
            p_email: email,
            p_payload: { version: 1, answers, customerDetails: { ...details, email } },
          })
          if (draftError) throw new Error('We could not securely save your signup progress. Please try again.')
          setSignupDraftToken(draftToken)
          const { data, error } = await client.auth.signUp({
            email, password,
            options: {
              emailRedirectTo: window.location.origin + '/get-matched',
              data: { signup_draft_token: draftToken, accepted_terms_version: currentTermsId },
            },
          })
          if (error && /already|registered|exists/i.test(error.message)) {
            setEmailInUse(true)
            setDuplicateEmail(email)
            setMessage('Email already exists. Try signing in, or enter a different email to create a new account.')
            return
          }
          if (error) throw error
          setSignupPassword(password)
          if (data.user && data.user.identities?.length === 0) {
            setEmailInUse(true)
            setDuplicateEmail(email)
            setMessage('Email already exists. Try signing in, or enter a different email to create a new account.')
            return
          }
          // With Confirm email disabled, Supabase signs a new user in and marks
          // the address confirmed immediately. Fail closed so a dashboard
          // configuration mistake cannot bypass ownership verification.
          if (emailVerificationRequired && data.session) {
            await client.auth.signOut({ scope: 'local' })
            setMessage('Email verification is not enabled in Supabase. Turn on Confirm email under Authentication → Sign In / Providers → Email, then create the account again.')
            return
          }
          if (!data.session) {
            if (emailVerificationRequired) {
              setAwaitingConfirmation(true)
              setMessage('')
            } else {
              setMessage('Your account was created, but no signed-in session was returned. Please sign in to continue.')
            }
            return
          }
          setAccountCreatedThisVisit(true)
        } else {
          const { error } = await client.auth.signInWithPassword({ email, password })
          if (error) throw error
          setMessage(selection ? 'Signed in. Review your details, then continue to payment.' : 'Signed in. Review your details, then continue to choose a listener and time.')
          return
        }
      }
      // A real Auth user check prevents an unconfirmed email from reaching booking.
      const { data, error } = await client.auth.getUser()
      if (error || !data.user) throw new Error('We could not verify the signed-in account. Please sign in again.')
      if (data.user.email?.toLowerCase() !== email) throw new Error('The signed-in account does not match this booking email. Please use the correct account.')
      if (emailVerificationRequired && !data.user.email_confirmed_at) throw new Error('Please verify your email address before continuing.')
      if (accountCreatedThisVisit && password !== signupPassword) {
        const { error: passwordUpdateError } = await client.auth.updateUser({ password })
        if (passwordUpdateError && !/different from the old password/i.test(passwordUpdateError.message)) throw passwordUpdateError
      }
      if (selection && displayQuote) {
        const { data: currentQuote, error: quoteError } = await client.rpc('booking_quote', { p_rate_code: selection.quote.rate_code })
        if (quoteError) throw quoteError
        if (!currentQuote) throw new Error('Could not check your current rate.')
        if (currentQuote.amount_cents !== displayQuote.amount_cents || currentQuote.duration_minutes !== displayQuote.duration_minutes) {
          setDisplayQuote(currentQuote as Quote)
          setMessage('Your rate has been updated for this account. Please review the new total and continue again.')
          return
        }
      }
      const savedDetails = { ...details, mobile: activeVerifiedPhone || details.mobile, email }
      const { error: profileError } = await client.from('profiles').upsert({
        id: data.user.id, first_name: savedDetails.firstName.trim(), last_name: savedDetails.lastName.trim(),
        preferred_name: savedDetails.preferredName.trim(), date_of_birth: savedDetails.dateOfBirth,
        mobile: savedDetails.mobile.trim(), contact_email: email, gender: savedDetails.gender || null,
      })
      if (profileError) throw profileError
      if (signupDraftToken) {
        await client.rpc('delete_signup_draft', { p_token: signupDraftToken })
        setSignupDraftToken('')
      }
      if (!selection) {
        onAccountReady?.()
        return
      }
      const { error: intakeError } = await client.rpc('save_intake', {
        p_slot: selection.slot.id, p_listener_gender: answers.listenerGender,
        p_topics: answers.topics, p_k6: answers.k6, p_note: answers.note.trim(),
        p_questionnaire_type: answers.questionnaire, p_k10: answers.k10,
        p_impact_score: answers.long.impact,
        p_long_answers: answers.questionnaire === 'long' ? answers.long : {},
      })
      if (intakeError) throw intakeError
      if (wellbeingScore(answers) === null) throw new Error('Complete the wellbeing check-in before payment.')
      openingCheckout = true
      if (selection.useCredit) {
        const booking = await bookWithCredit(selection.slot.id, selection.holdToken)
        sessionStorage.removeItem('listen-booking-draft')
        sessionStorage.removeItem('listen-booking-active')
        window.location.assign(`/booking-confirmation?booking_id=${booking.id}`)
      } else {
        const checkoutUrl = await createCheckout(selection.slot.id, selection.holdToken, selection.quote.rate_code)
        sessionStorage.setItem('listen-checkout-return', '1')
        window.location.assign(checkoutUrl)
      }
    } catch (error) {
      const authError = error as { status?: number; message?: string }
      if (authError.status === 429) {
        const seconds = Number(authError.message?.match(/(\d+)\s*seconds?/i)?.[1] ?? 60)
        setRetryUntil(Date.now() + seconds * 1000)
        setMessage('Supabase is temporarily limiting email requests. Check your inbox first in case the account was created, then try again after the timer.')
      } else if (openingCheckout) setCheckoutError(errorMessage(error))
      else setMessage(errorMessage(error))
    }
    finally { setBusy(false) }
  }
  return <>
    <div className={`details-layout${selection ? '' : ' details-layout-account'}`}><form className="details-form" onSubmit={submit}>
      <header className="details-heading"><span className="match-eyebrow">{selection ? 'Final step before payment' : 'Save your match'}</span><h1 id="match-heading">{signinOnly ? 'Welcome back.' : accountCreatedThisVisit ? 'Your account is ready.' : session ? selection ? 'Complete your booking.' : 'Continue to your matches.' : 'Create your account.'}</h1><p>{signinOnly ? 'Sign in to continue.' : accountCreatedThisVisit ? selection ? 'Your email is verified. Review your booking and proceed when you’re ready.' : 'Continue to choose your listener.' : 'We’ll use these details to prepare your booking and contact you about your appointment.'}</p>
        {session && <div className="details-signed-in"><CheckCircle2 size={20} aria-hidden="true" /><span>{accountCreatedThisVisit ? 'Email verified' : 'Signed in'} as <strong>{session.user.email}</strong></span><button type="button" onClick={switchAccount} disabled={busy}>Use another account</button></div>}
      </header>
      <div className="details-grid">
        {!signinOnly && <>
        <label><span>First name</span><input autoComplete="given-name" value={details.firstName} onChange={event => update('firstName', event.target.value)} required /></label>
        <label><span>Last name</span><input autoComplete="family-name" value={details.lastName} onChange={event => update('lastName', event.target.value)} required /></label>
        <label className="details-wide"><span>Preferred name <small>Optional</small></span><input autoComplete="nickname" value={details.preferredName} onChange={event => update('preferredName', event.target.value)} /></label>
        <label><span>Date of birth</span><DateOfBirthPicker max={adultCutoff()} value={details.dateOfBirth} onChange={value => update('dateOfBirth', value)} /></label>
        <div className="details-mobile-field"><label htmlFor="details-mobile"><span>Mobile</span></label><div className="details-mobile-row"><input id="details-mobile" type="tel" inputMode="numeric" autoComplete="tel" placeholder="04xxxxxxxx" pattern="04[0-9]{8}" title="Enter 10 digits starting with 04" maxLength={10} value={activeVerifiedPhone || details.mobile} onChange={event => update('mobile', event.target.value.replace(/\D/g, '').slice(0, 10))} readOnly={!!activeVerifiedPhone} required />{phoneVerificationEnabled && session && (verifiedPhone ? <span className="details-verified"><CheckCircle2 size={18} /> Verified</span> : <button type="button" onClick={sendCode} disabled={busy || retrySeconds > 0 || !supabase}>{retrySeconds > 0 ? `Retry ${retrySeconds}s` : 'Verify'}</button>)}</div></div>
        </>}
        <label className={verifiedEmail ? 'details-email-verified' : awaitingConfirmation ? 'details-email-pending' : duplicateEmailEntered ? 'details-email-error' : ''}><span>Email {verifiedEmail ? <small className="details-email-status details-email-status-verified"><LockKeyhole size={12} aria-hidden="true" /> Verified</small> : awaitingConfirmation && <small className="details-email-status"><LockKeyhole size={12} aria-hidden="true" /> Verification pending</small>}</span><span className="details-email-input"><input type="email" autoComplete="email" placeholder="you@example.com" pattern="[^\s@]+@[^\s@]+\.[^\s@]{2,}" title={verifiedEmail ? 'This verified email is linked to the signed-in account.' : awaitingConfirmation ? 'Use “Change email address” below before entering another address.' : 'Enter a valid email address, including university and international domains.'} value={session?.user.email ?? details.email} onChange={event => update('email', event.target.value)} readOnly={!!session || awaitingConfirmation} aria-invalid={duplicateEmailEntered || undefined} aria-describedby={duplicateEmailEntered ? 'details-email-error' : undefined} required />{(verifiedEmail || awaitingConfirmation) && <LockKeyhole size={18} aria-hidden="true" />}</span></label>
        {!signinOnly &&
        <label><span>Gender <small>Optional</small></span><select value={details.gender} onChange={event => update('gender', event.target.value)}><option value="">Prefer not to say</option><option value="male">Male</option><option value="female">Female</option><option value="other">Other</option></select></label>
        }
        {canEditNewPassword && <>
          <label><span>{accountCreatedThisVisit ? 'Password' : 'Create a password'}</span><input type="password" autoComplete="new-password" minLength={8} value={password} onChange={event => setPassword(event.target.value)} required /></label>
          <label className={passwordMismatch ? 'details-password-error' : ''}><span>Confirm password</span><input type="password" autoComplete="new-password" minLength={8} value={confirmPassword} onChange={event => setConfirmPassword(event.target.value)} aria-invalid={passwordMismatch || undefined} aria-describedby={passwordMismatch ? 'details-password-error' : undefined} required /></label>
        </>}
        {!session && accountMode === 'signin' && <label className="details-wide"><span>Your password</span><input type="password" autoComplete="current-password" minLength={8} value={password} onChange={event => setPassword(event.target.value)} required /></label>}
      </div>
      {!supabase && <p role="alert" className="details-message">Online accounts are not configured yet.</p>}
      {passwordMismatch && <p id="details-password-error" role="alert" className="details-message details-message-error">Passwords do not match. Please enter the same password in both fields.</p>}
      {!session && awaitingConfirmation && <section className="details-email-otp" aria-labelledby="email-code-heading">
        <div><strong id="email-code-heading">Verify your email</strong><span>Enter the code sent to {details.email}.</span></div>
        <div className="details-email-otp-row"><input aria-label="Email verification code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6,8}" maxLength={8} placeholder="Verification code" value={emailOtp} onChange={event => setEmailOtp(event.target.value.replace(/\D/g, '').slice(0, 8))} /><button type="button" onClick={verifyEmailCode} disabled={busy || emailOtp.length < 6}>{busy ? 'Checking…' : 'Verify email'}</button></div>
        <button type="button" className="details-email-resend" onClick={resendEmailCode} disabled={busy || retrySeconds > 0}>{retrySeconds > 0 ? `Send again in ${retrySeconds}s` : 'Send a new code'}</button>
        <button type="button" className="details-email-resend" onClick={changePendingEmail} disabled={busy}>Change email address</button>
      </section>}
      {!session && <div className="details-existing-account"><span>Already have an account?</span><a href="/login">Sign in</a></div>}
      {!session && accountMode === 'signup' && <label className="details-terms-consent"><input type="checkbox" checked={acceptedTerms} onChange={event => setAcceptedTerms(event.target.checked)} disabled={!currentTermsId} required /><span>I agree to the current <a href="/terms-and-conditions" target="_blank" rel="noreferrer">Terms and Conditions</a>.</span></label>}
      <div className="details-actions"><button type="button" className="details-back" onClick={backToBooking} disabled={busy}><ArrowLeft size={18} /> {selection ? 'Back to times' : 'Back to questionnaire'}</button><button type="submit" disabled={busy || loading || !supabase || passwordMismatch || (!session && retrySeconds > 0) || (selection && (holdSeconds <= 0 || !holdValid || holdChecking)) || duplicateEmailEntered || (!session && accountMode === 'signup' && (awaitingConfirmation || !acceptedTerms || !currentTermsId))}>{busy ? <><LoaderCircle className="details-button-spinner" size={18} aria-hidden="true" /> {selection?.useCredit ? 'Confirming with your credit…' : selection ? 'Opening secure payment…' : 'Saving your account…'}</> : <>{session ? selection ? selection.useCredit ? 'Confirm with session credit' : 'Proceed to payment' : 'Choose your listener and time' : awaitingConfirmation && accountMode === 'signup' ? 'Verify your email above' : accountMode === 'signup' ? 'Create account and continue' : 'Sign in and continue'} <ArrowRight size={18} /></>}</button></div>
      {visibleMessage && <p id={duplicateEmailEntered ? 'details-email-error' : undefined} role={duplicateEmailEntered ? 'alert' : 'status'} className={'details-message details-action-message' + (duplicateEmailEntered ? ' details-message-error' : '')}>{visibleMessage}</p>}
      {checkoutError && <p role="alert" className="details-message details-message-error details-action-message">{checkoutError} Please try again. If the problem continues, <a href="/contact">contact support</a>.</p>}
    </form>
    {selection && displayQuote && <aside className="details-review"><h2>Review your booking</h2><div className="details-hold" role="status"><strong>{holdSeconds > 0 ? holdTime : 'Hold expired'}</strong><span>{holdSeconds > 0 ? holdChecking ? 'Checking your hold…' : holdValid ? 'This time is held for you' : 'Could not verify this hold' : 'Choose a new time to continue'}</span></div><dl><div><dt>Listener</dt><dd>{selection.listener.name}</dd></div><div><dt>Time</dt><dd>{new Date(selection.slot.starts_at).toLocaleString('en-AU')}</dd></div><div><dt>Session</dt><dd>{displayQuote.label} · {displayQuote.duration_minutes} minutes</dd></div><div><dt>Questionnaire</dt><dd>{answers.questionnaire === 'long' ? 'Long questionnaire' : 'Short check-in'}</dd></div><div><dt>Topics</dt><dd>{answers.topics.join(', ')}</dd></div><div><dt>Listener preference</dt><dd>{answers.listenerGender}</dd></div><div><dt>{wellbeingScoreLabel(answers)}</dt><dd>{wellbeingScore(answers)} / {answers.questionnaire === 'long' ? 50 : 24}</dd></div>{answers.note && <div><dt>Your note</dt><dd>{answers.note}</dd></div>}</dl><p><strong>{selection.useCredit ? 'Payment: 1 standard-session credit' : `Estimated rate: ${money(displayQuote.amount_cents)} AUD`}</strong></p><p>{selection.useCredit ? 'Your credit is deducted only when this appointment is confirmed.' : 'Complete your account within the hold time. After checkout starts, Stripe gives you its own payment window.'}</p></aside>}</div>
    {phoneVerificationEnabled && pendingPhone && <div className="details-dialog-backdrop" onClick={() => setPendingPhone('')}><section className="details-dialog" role="dialog" aria-modal="true" aria-labelledby="verification-title" onClick={event => event.stopPropagation()}>
      <button type="button" className="details-dialog-close" aria-label="Close" onClick={() => setPendingPhone('')}><X size={20} /></button><h2 id="verification-title">Verify your mobile</h2><p>Enter the code sent to {toLocal(pendingPhone)}. After verification, this number will be locked to your account.</p>
      <form onSubmit={verifyCode}><label htmlFor="verification-code">Verification code</label><input id="verification-code" type="text" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} value={code} onChange={event => setCode(event.target.value.replace(/\D/g, '').slice(0, 6))} autoFocus required /><button type="submit" disabled={busy || code.length !== 6}>{busy ? 'Checking…' : 'Verify code'}</button></form>
      <button type="button" className="details-resend" disabled={busy || retrySeconds > 0} onClick={sendCode}>{retrySeconds ? `Resend in ${retrySeconds}s` : 'Resend code'}</button>{codeMessage && <p role="status" className="details-message">{codeMessage}</p>}
    </section></div>}
  </>
}
export default DetailsPage
