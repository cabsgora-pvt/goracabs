# Per-minute cron pingers (systemd timers)

`scripts/cron-ping.js` POSTs `/api/cron/dispatch` (4 pings, 15 s apart) and
`/api/cron/notifications` every minute with the `x-cron-secret` from `.env.local`.

They used to be PM2 apps with `cron_restart`, but PM2 7 stopped re-arming them on
prod (2026-12-19/20) without any error, so they now run as systemd timers.

Install / update on the server:

    cp deploy/systemd/gora-cron-*.service deploy/systemd/gora-cron-*.timer /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --now gora-cron-dispatch.timer gora-cron-notifications.timer

Check: `systemctl list-timers | grep gora`, `journalctl -u gora-cron-dispatch -n 20`,
and `curl -s localhost:3000/api/health` → `"cron":"ok"`.
