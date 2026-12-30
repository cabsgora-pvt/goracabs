import { Baloo_2, Poppins } from 'next/font/google'

// The rider app's two fonts (gora_user AppTheme): Baloo 2 headings, Poppins
// text (Baloo 2 also covers Devanagari headings). Self-hosted by Next at build time.
export const displayFont = Baloo_2({ subsets: ['latin', 'devanagari'], weight: ['500', '600', '700', '800'], variable: '--font-display', display: 'swap' })
export const bodyFont = Poppins({ subsets: ['latin', 'latin-ext'], weight: ['400', '500', '600', '700'], variable: '--font-body', display: 'swap' })

export const siteFontClass = `${displayFont.variable} ${bodyFont.variable}`
