'use client'

import { useEffect } from 'react'

/** The admin's dark theme lives on <html class="dark">. The website has no dark
 *  look, so drop the class if it arrived here through a client-side navigation. */
export function ThemeReset() {
  useEffect(() => { document.documentElement.classList.remove('dark') }, [])
  return null
}
