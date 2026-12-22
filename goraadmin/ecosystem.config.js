module.exports = {
  apps: [
    {
      name: 'goraadmin',
      cwd: '/var/www/goraadmin/goraadmin',
      script: 'node_modules/next/dist/bin/next',
      args: 'start -p 3000',
      instances: 1,
      exec_mode: 'fork',
      autorestart: true,
      max_memory_restart: '600M',
      env: {
        NODE_ENV: 'production',
        PORT: 3000,
      },
      log_date_format: 'YYYY-MM-DD HH:mm:ss',
      error_file: '/var/log/goraadmin-error.log',
      out_file: '/var/log/goraadmin-out.log',
    },

    // ── Daily 03:15: rebuild the ETA speed profile ────────────────────────────
    // NOT run by PM2 any more (since 2026-12-22): systemd timer
    // deploy/systemd/gora-speed-cron.{service,timer}, for the same reason as
    // the per-minute jobs below. /api/cron/speed-profile is the only writer of
    // SpeedProfile; without it every ETA uses DEFAULT_SPEED_KMPH.
    //
    // ── Every minute: due push notifications + dispatch sweep ─────────────────
    // NOT run by PM2 any more. PM2 7's per-minute cron_restart silently stopped
    // re-arming on prod (dispatch last ran 2026-12-19, notifications 2026-12-20;
    // pm2.log "stale exit event ignored"), and /api/health showed cron "stale".
    // They are systemd timers now: deploy/systemd/gora-cron-*.{service,timer}
    // (install: copy to /etc/systemd/system, `systemctl daemon-reload`,
    // `systemctl enable --now gora-cron-dispatch.timer gora-cron-notifications.timer`).
    // A oneshot service never overlaps itself, and timers survive reboots.
    // Do not add goraadmin-cron-* apps back here — both would run.
  ],
}
