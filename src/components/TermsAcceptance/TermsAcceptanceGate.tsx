import { FileWarning } from 'lucide-react'
import { useEffect, useState } from 'react'
import { errorMessage, getSupabase, type TermsVersion } from '../../lib/supabase'
import { useSession } from '../../lib/useSession'
import TermsDocument from '../TermsDocument/TermsDocument'
import './TermsAcceptanceGate.css'

export default function TermsAcceptanceGate() {
  const { session, loading } = useSession()
  const [terms, setTerms] = useState<TermsVersion | null>(null)
  const [accepting, setAccepting] = useState(false)
  const [message, setMessage] = useState('')
  useEffect(() => {
    if (loading || !session?.user.id) return
    let active = true
    void Promise.resolve(getSupabase().rpc('pending_current_terms')).then(({ data, error }) => {
      if (!active) return
      if (error) throw error
      setTerms(((data || [])[0] as TermsVersion | undefined) || null)
    }).catch(error => { if (active) setMessage(errorMessage(error)) })
    return () => { active = false }
  }, [loading, session?.user.id])
  if (!session || !terms) return null
  const accept = async () => {
    setAccepting(true); setMessage('')
    try {
      const { error } = await getSupabase().rpc('accept_terms', { p_terms_version: terms.id })
      if (error) throw error
      setTerms(null)
    } catch (error) { setMessage(errorMessage(error)) } finally { setAccepting(false) }
  }
  return <div className="terms-gate-backdrop" role="presentation">
    <section className="terms-gate" role="dialog" aria-modal="true" aria-labelledby="terms-gate-title" aria-describedby="terms-gate-description">
      <header><div className="terms-gate-icon"><FileWarning aria-hidden="true" /></div><div><span>Terms updated · Version {terms.version}</span><h2 id="terms-gate-title">Please review our updated Terms</h2><p id="terms-gate-description">Our Terms of Service have changed. Review what changed and accept the current version to continue.</p></div></header>
      <section className="terms-gate-summary"><strong>What changed</strong><p>{terms.change_summary}</p></section>
      <div className="terms-gate-document" tabIndex={0}><TermsDocument content={terms.content} /></div>
      <footer><div><span>Published {new Date(terms.published_at).toLocaleDateString('en-AU', { dateStyle: 'long' })}</span>{message && <p role="alert">{message}</p>}</div><button type="button" onClick={() => void accept()} disabled={accepting}>{accepting ? 'Accepting…' : 'Accept updated Terms'}</button></footer>
    </section>
  </div>
}
