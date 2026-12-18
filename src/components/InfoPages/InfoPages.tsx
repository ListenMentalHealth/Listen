import About from '../About/About'
import BenefitsSection from '../BenefitsSection/BenefitsSection'
import { useEffect, useState } from 'react'
import { errorMessage, getSupabase, type TermsVersion } from '../../lib/supabase'
import TermsDocument from '../TermsDocument/TermsDocument'
import './InfoPages.css'

export function AboutPage() { return <div className="info-page"><header><span>About us</span><h1>Peer support built around listening.</h1><p>Learn who we are and why we’re creating a more approachable way for university students to talk.</p></header><About /></div> }
export function ServicesPage() { return <div className="info-page"><header><span>Our services</span><h1>Support for the moments that feel heavy.</h1><p>Explore how Listen Mental Health can help you check in, connect and keep moving forward.</p></header><BenefitsSection /></div> }
export function StrategyPage() { return <section className="info-page strategy-page"><header><span>Our strategy</span><h1>Make asking for support feel easier.</h1><p>We’re building around three simple priorities.</p></header><div className="strategy-grid"><article><b>01</b><h2>Accessible</h2><p>Make it simple for students to understand their options and take a first step.</p></article><article><b>02</b><h2>Human</h2><p>Create supportive conversations that feel personal, respectful and unhurried.</p></article><article><b>03</b><h2>Practical</h2><p>Help students notice progress and decide what support makes sense next.</p></article></div></section> }
export function TermsAndConditionsPage() {
  const [terms, setTerms] = useState<TermsVersion | null>(null)
  const [message, setMessage] = useState('Loading current Terms…')
  useEffect(() => {
    let active = true
    void Promise.resolve(getSupabase().rpc('public_current_terms')).then(({ data, error }) => {
      if (error) throw error
      if (active) { setTerms(((data || [])[0] as TermsVersion | undefined) || null); setMessage('') }
    }).catch(error => { if (active) setMessage(errorMessage(error)) })
    return () => { active = false }
  }, [])
  return <section className="info-page legal-page"><header><span>Legal</span><h1>{terms?.title || 'Terms and Conditions'}</h1><p>These terms explain the conditions for using Listen Mental Health and booking peer-support sessions.</p></header><div className="legal-content">{terms ? <><p className="legal-updated">Version {terms.version} · Published {new Date(terms.published_at).toLocaleDateString('en-AU', { dateStyle: 'long' })}</p><TermsDocument content={terms.content} /></> : <p role="status">{message || 'No published Terms are available.'}</p>}</div></section>
}
