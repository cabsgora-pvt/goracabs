import { ChevronDown } from 'lucide-react'
import type { SiteFaq } from '@/lib/site-data'

/** FAQs as native disclosure widgets: work without JavaScript, keyboard-friendly. */
export function FaqList({ faqs }: { faqs: SiteFaq[] }) {
  return (
    <div className="divide-y divide-gray-200 rounded-3xl bg-white ring-1 ring-gray-200">
      {faqs.map((f, i) => (
        <details key={i} className="group px-5 py-1 sm:px-6 [&_summary::-webkit-details-marker]:hidden">
          <summary className="flex cursor-pointer list-none items-center justify-between gap-4 py-4 font-semibold text-gora-ink focus:outline-none focus-visible:text-gora-blue">
            {f.q}
            <ChevronDown className="h-5 w-5 shrink-0 text-gora-muted transition group-open:rotate-180" aria-hidden />
          </summary>
          <p className="pb-5 leading-relaxed text-gora-muted">{f.a}</p>
        </details>
      ))}
    </div>
  )
}

/** schema.org FAQPage for search engines (same text as on the page). */
export function FaqJsonLd({ faqs }: { faqs: SiteFaq[] }) {
  if (!faqs.length) return null
  const data = {
    '@context': 'https://schema.org',
    '@type': 'FAQPage',
    mainEntity: faqs.map(f => ({ '@type': 'Question', name: f.q, acceptedAnswer: { '@type': 'Answer', text: f.a } })),
  }
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(data).replace(/</g, '\\u003c') }} />
}
