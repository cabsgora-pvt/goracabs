# Scheduled jobs (systemd timers)

`scripts/cron-ping.js` POSTs `/api/cron/dispatch` (4 pings, 15 s apart) and
`/api/cron/notifications` every minute with the `x-cron-secret` from `.env.local`.

They used to be PM2 apps with `cron_restart`, but PM2 7 stopped re-arming them on
prod (2026-12-19/20) without any error, so they now run as systemd timers.

`scripts/speed-profile-cron.js` rebuilds the ETA speed profile daily at 03:15
(server time, UTC) — `gora-speed-cron.timer` (Persistent=true: a run missed while
the server was off happens at boot). It was the PM2 app `goraadmin-speed-cron`
with the same `cron_restart` pattern until 2026-12-22.

Install / update on the server:

    cp deploy/systemd/gora-*.service deploy/systemd/gora-*.timer /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --now gora-cron-dispatch.timer gora-cron-notifications.timer gora-speed-cron.timer
    pm2 delete goraadmin-speed-cron; pm2 save   # once, when moving off PM2

Check: `systemctl list-timers | grep gora`, `journalctl -u gora-cron-dispatch -n 20`,
and `curl -s localhost:3000/api/health` → `"cron":"ok"`.
