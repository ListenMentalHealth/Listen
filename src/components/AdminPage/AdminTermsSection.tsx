import { Download, FileText, Upload } from 'lucide-react'
import { useState, type ChangeEvent, type FormEvent } from 'react'
import type { TermsVersion } from '../../lib/supabase'
import TermsDocument from '../TermsDocument/TermsDocument'

export type PublishTermsInput = { title: string; content: string; changeSummary: string; sourceFilename: string }
type Props = { versions: TermsVersion[]; busy: boolean; loadError: string; onPublish: (input: PublishTermsInput) => Promise<boolean> }

export default function AdminTermsSection({ versions, busy, loadError, onPublish }: Props) {
  const [title, setTitle] = useState('Terms and Conditions')
  const [content, setContent] = useState('')
  const [changeSummary, setChangeSummary] = useState('')
  const [sourceFilename, setSourceFilename] = useState('')
  const [fileError, setFileError] = useState('')
  const loadFile = async (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0]
    if (!file) return
    setFileError('')
    const extension = file.name.toLowerCase().split('.').pop()
    if (!['txt', 'md'].includes(extension || '')) { setFileError('Choose a plain text (.txt) or Markdown (.md) file.'); return }
    if (file.size > 1024 * 1024) { setFileError('The Terms file must be 1 MB or smaller.'); return }
    const text = await file.text()
    setContent(text); setSourceFilename(file.name)
  }
  const submit = async (event: FormEvent) => {
    event.preventDefault()
    if (!window.confirm('Publish these Terms? Every user who has not accepted this version will be asked to review it when signed in.')) return
    if (await onPublish({ title, content, changeSummary, sourceFilename })) {
      setContent(''); setChangeSummary(''); setSourceFilename('')
    }
  }
  const downloadVersion = (version: TermsVersion) => {
    const blob = new Blob([version.content], { type: 'text/plain;charset=utf-8' })
    const url = URL.createObjectURL(blob)
    const link = document.createElement('a')
    link.href = url
    link.download = version.source_filename || `terms-and-conditions-v${version.version}.txt`
    document.body.appendChild(link)
    link.click()
    link.remove()
    URL.revokeObjectURL(url)
  }
  return <section className="admin-section admin-terms-section">
    <header className="admin-section-heading"><div><span>Legal content</span><h2>Terms and Conditions</h2><p>Upload, review and publish the Terms shown during signup.</p></div></header>
    {loadError && <p className="admin-inline-error" role="alert">{loadError}</p>}
    <div className="admin-terms-layout">
      <form className="admin-terms-editor" onSubmit={submit}>
        <label className="admin-terms-upload"><Upload aria-hidden="true" /><strong>Upload a Terms file</strong><span>TXT or Markdown, up to 1 MB. You can edit it before publishing.</span><input type="file" accept=".txt,.md,text/plain,text/markdown" onChange={event => void loadFile(event)} /></label>
        {sourceFilename && <p className="admin-terms-file"><FileText />{sourceFilename}</p>}
        {fileError && <p className="admin-inline-error" role="alert">{fileError}</p>}
        <label>Document title<input value={title} onChange={event => setTitle(event.target.value)} required minLength={3} maxLength={160} /></label>
        <label>What changed?<textarea value={changeSummary} onChange={event => setChangeSummary(event.target.value)} required minLength={10} maxLength={2000} rows={4} placeholder="Summarise the important changes users should review." /></label>
        <label>Terms content<textarea className="admin-terms-content" value={content} onChange={event => setContent(event.target.value)} required minLength={100} maxLength={100000} rows={18} placeholder="Upload a file or enter the Terms here." /></label>
        <button className="admin-primary-button" type="submit" disabled={busy || content.trim().length < 100 || changeSummary.trim().length < 10}>{busy ? 'Publishing…' : 'Publish new version'}</button>
      </form>
      <aside className="admin-terms-preview"><span>Preview</span><h3>{title || 'Terms and Conditions'}</h3>{content ? <TermsDocument content={content} /> : <p>Upload or enter the new Terms to preview them here.</p>}</aside>
    </div>
    <div className="admin-terms-history"><h3>Published versions</h3>{versions.map(version => <article key={version.id}><div><strong>Version {version.version}</strong><span>{new Date(version.published_at).toLocaleString('en-AU', { dateStyle: 'medium', timeStyle: 'short' })}</span></div><p>{version.change_summary}</p><button type="button" className="admin-terms-download" onClick={() => downloadVersion(version)} aria-label={`Download Terms version ${version.version}`}><Download aria-hidden="true" />Download</button></article>)}</div>
  </section>
}
