import type { ReactNode } from 'react'
import './TermsDocument.css'

type Block = { kind: 'heading' | 'paragraph' | 'bullets' | 'numbers'; level?: number; lines: string[] }

function blocksFor(content: string) {
  const blocks: Block[] = []
  const lines = content.replace(/\r/g, '').split('\n')
  let paragraph: string[] = []
  const flush = () => { if (paragraph.length) { blocks.push({ kind: 'paragraph', lines: paragraph }); paragraph = [] } }
  for (let index = 0; index < lines.length;) {
    const line = lines[index].trim()
    if (!line) { flush(); index += 1; continue }
    const markdownHeading = /^(#{1,3})\s+(.+)$/.exec(line)
    const numberedHeading = /^\d+\.\s+\S/.test(line)
    if (markdownHeading || numberedHeading) {
      flush(); blocks.push({ kind: 'heading', level: markdownHeading?.[1].length || 2, lines: [markdownHeading?.[2] || line] }); index += 1; continue
    }
    if (/^[-*]\s+/.test(line)) {
      flush(); const items: string[] = []
      while (index < lines.length && /^[-*]\s+/.test(lines[index].trim())) items.push(lines[index++].trim().replace(/^[-*]\s+/, ''))
      blocks.push({ kind: 'bullets', lines: items }); continue
    }
    if (/^\d+\)\s+/.test(line)) {
      flush(); const items: string[] = []
      while (index < lines.length && /^\d+\)\s+/.test(lines[index].trim())) items.push(lines[index++].trim().replace(/^\d+\)\s+/, ''))
      blocks.push({ kind: 'numbers', lines: items }); continue
    }
    paragraph.push(line); index += 1
  }
  flush()
  return blocks
}

export default function TermsDocument({ content }: { content: string }) {
  return <div className="terms-document">{blocksFor(content).map((block, index) => {
    if (block.kind === 'heading') {
      const Heading = (`h${Math.min(3, Math.max(2, block.level || 2))}`) as keyof React.JSX.IntrinsicElements
      return <Heading key={index}>{block.lines[0]}</Heading>
    }
    if (block.kind === 'bullets' || block.kind === 'numbers') {
      const List = (block.kind === 'bullets' ? 'ul' : 'ol') as 'ul' | 'ol'
      return <List key={index}>{block.lines.map((line, item) => <li key={item}>{line}</li>)}</List>
    }
    return <p key={index}>{block.lines.reduce<ReactNode[]>((nodes, line, lineIndex) => [...nodes, lineIndex ? <br key={`br-${lineIndex}`} /> : null, line], [])}</p>
  })}</div>
}
