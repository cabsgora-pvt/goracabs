// In-process heartbeat for the scheduled cron routes, read by /api/health.
//
// goraadmin runs as ONE PM2 fork instance (ecosystem.config.js) and the
// pingers call it over loopback, so the process that serves /api/health is the
// one that ran the cron — module state on globalThis is enough (no DB write
// every 15 s). After a restart there is no beat until the next ping; health
// reports 'starting' for that first window instead of 'stale'.

type Beat = { at: number; failedSteps: number }

const g = globalThis as any
const beats: Map<string, Beat> = g.__goraCronBeats || (g.__goraCronBeats = new Map())
const bootAt: number = g.__goraBootAt || (g.__goraBootAt = Date.now())

/** How old each scheduled cron's last run may be before health says 'stale'.
 *  dispatch is pinged every 15 s, notifications every minute (ecosystem). */
export const CRON_MAX_AGE_MS: Record<string, number> = {
  dispatch: 2 * 60_000,
  notifications: 3 * 60_000,
}

export function recordCronBeat(name: string, failedSteps = 0, now = Date.now()): void {
  beats.set(name, { at: now, failedSteps })
}

export type CronState = 'ok' | 'starting' | 'stale' | 'step_errors'

/** 'stale' when a watched cron has not run within its max age (and the process
 *  has been up longer than that), 'step_errors' when the last dispatch run had
 *  a failed step, 'starting' right after boot, else 'ok'. */
export function cronState(now = Date.now()): CronState {
  let starting = false
  let errors = false
  for (const [name, maxAge] of Object.entries(CRON_MAX_AGE_MS)) {
    const b = beats.get(name)
    if (!b) {
      if (now - bootAt <= maxAge) { starting = true; continue }
      return 'stale'
    }
    if (now - b.at > maxAge) return 'stale'
    if (b.failedSteps > 0) errors = true
  }
  if (errors) return 'step_errors'
  return starting ? 'starting' : 'ok'
}
