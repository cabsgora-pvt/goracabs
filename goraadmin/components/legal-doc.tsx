// Public legal page layout (/privacy, /terms) — linked from both apps and the
// Play Store listing. Plain server-rendered HTML, no login.
export type LegalSection = { h: string; p: string[] }

export function LegalDoc({ title, updated, intro, groups }: {
  title: string
  updated: string
  intro: string
  groups: { name: string; sections: LegalSection[] }[]
}) {
  return (
    <main className="min-h-screen bg-white text-gray-800">
      <div className="max-w-3xl mx-auto px-5 py-10">
        <p className="text-sm font-semibold text-[#1C2656]">Gora Cabs</p>
        <h1 className="text-3xl font-bold text-gray-900 mt-1">{title}</h1>
        <p className="text-sm text-gray-500 mt-1">Last updated: {updated}</p>
        <p className="mt-6 leading-relaxed">{intro}</p>
        {groups.map(g => (
          <section key={g.name} className="mt-10">
            <h2 className="text-xl font-bold text-gray-900 border-b pb-2">{g.name}</h2>
            {g.sections.map(s => (
              <div key={s.h} className="mt-5">
                <h3 className="font-semibold text-gray-900">{s.h}</h3>
                {s.p.map((t, i) => <p key={i} className="mt-1 leading-relaxed text-gray-700">{t}</p>)}
              </div>
            ))}
          </section>
        ))}
        <p className="mt-12 text-sm text-gray-500">
          Questions? Write to <a className="text-[#1C2656] underline" href="mailto:support@goracabs.com">support@goracabs.com</a> or use Help &amp; Support in the app.
        </p>
      </div>
    </main>
  )
}
