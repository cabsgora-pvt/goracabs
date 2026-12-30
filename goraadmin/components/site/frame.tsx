import { SiteHeader } from './header'
import { SiteFooter } from './footer'
import { ThemeReset } from './theme-reset'
import { siteFontClass } from '@/lib/site-fonts'
import { STORE } from '@/lib/site-data'
import { MobileAppBar } from './mobile-app-bar'

/** Header + page + footer of the public website, with its fonts. */
export function SiteFrame({ children }: { children: React.ReactNode }) {
  return (
    <div className={`gora-site ${siteFontClass} flex min-h-screen flex-col bg-white font-body text-gora-text`}>
      <ThemeReset />
      <a href="#main" className="sr-only focus:not-sr-only focus:fixed focus:left-4 focus:top-4 focus:z-[60] focus:rounded-xl focus:bg-gora-ink focus:px-4 focus:py-2 focus:text-white">
        Skip to content
      </a>
      <SiteHeader />
      <main id="main" className="flex-1">{children}</main>
      <SiteFooter />
      <MobileAppBar storeUrl={STORE.rider} />
    </div>
  )
}
