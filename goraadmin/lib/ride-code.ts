// The ride code people use to point at a ride (Dec 2026): the last six
// characters of the ride id, upper case — "#A1B2C3". The rider app shows it
// as "Ride ID #A1B2C3", the captain app as "Ride code A1B2C3"; admin search
// finds the ride from it.

/** The code for a ride id ('' for none). */
export function rideCode(id: any): string {
  const t = String(id ?? '').trim()
  return (t.length <= 6 ? t : t.slice(-6)).toUpperCase()
}

/** A typed search that is a ride code ("#a1b2c3", "A1B2C3") → its six hex characters, else ''. */
export function rideCodeOf(search: any): string {
  const m = /^#?\s*([a-f0-9]{6})$/i.exec(String(search ?? '').trim())
  return m ? m[1].toLowerCase() : ''
}
