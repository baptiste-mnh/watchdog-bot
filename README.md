# Watch Dog

Health reports for a Linux server, with or without Docker, sent to Telegram.

**Daily alert** (07:07, `alert.sh`): new critical CVEs in running images and in the
host's OS packages (Trivy, any distro). Each finding is tracked in
`state/findings.json` (open / resolved). It writes only when a finding is new,
comes back, becomes fixable (🛠️ a fix was published), or is resolved (gone at
the next 07:07 run). Lower severities are tracked too, without being
reported, to catch rating changes: ⬆️ now critical, ⬇️ downgraded (still there,
so not "resolved"). Dots: 🔴 critical, 🟠 high, 🟡 below high, 🟢 resolved.

**Health check** (every minute, `health.sh`): containers stopped, unhealthy or
crash-looping (Docker Swarm services too), sites (`SITES`) that don't answer the expected status code, disks at 90% or more
(`HEALTH_DISK_WARN`). A problem is sent after 5 minutes without a break
(`HEALTH_DELAY_MIN`), a site with an unexpected status at once (`HEALTH_SITE_DELAY_MIN`), and "Resolved" after 5 minutes fine without a break, with
how long it lasted. No message while nothing changes. State: `state/health.json`.
With `PEER_SITES` (and `PEER_NAME`), it also checks another server's public
sites from here (cross-monitoring): the only way to hear that a server, or its
Internet access, is down. The work is split: each server checks its own
local URLs (`http://127.0.0.1:port`, private IPs) and the other server's public
ones, so each public site is checked from outside and alerted once.

**Weekly report** (Sunday 12:00, `report.sh`) checks:

- 🐳 **Images**: running containers with a newer image (current → new version)
- 🚨 **Open critical findings**: those the daily alert reported and that are still open, with the date first seen
- 🔍 **Image CVEs**: critical and high CVEs in running images ([Trivy](https://trivy.dev), DB refreshed each run)
- 💾 **Disk**: free space per device, Docker space to reclaim
- 🛡️ **OS security**: critical/high CVEs in OS packages (Trivy, any distro), security updates available (dnf or apt), reboot needed
- 📦 **Containers**: unhealthy, crashed or restart-looping containers
- 🌐 **Sites**: the URLs of `SITES` answer the expected status code, TLS certificates not about to expire
- 🖥️ **System**: uptime, load, RAM, kernel, failed systemd units

## Install

Needs bash, curl, python3, openssl, flock.

Docker is optional. Without it (a Raspberry Pi, for example), the image and
container checks are skipped, and Trivy runs as a binary, saved in `bin/`
(amd64 or arm64), to scan the OS packages. No root needed.

```bash
git clone https://github.com/baptiste-mnh/watchdog-bot.git ~/watchdog-bot && cd ~/watchdog-bot
cp .env.example .env && chmod 600 .env   # fill in token, chat id, server name
./report.sh --dry-run  # print the report without sending it
./alert.sh --dry-run   # list current critical findings
./health.sh --dry-run  # list current health problems
./install.sh           # cron: "started" message at boot, report Sunday 12:00 and 5 min after each boot, alert daily 07:07, health every minute
```

Update: `git pull`. The cron runs the files in place.

Logs: one file per run in `logs/` (`report-YYYY-MM-DD.log`, `alert-…`, `health-…`), deleted
after 30 days (`LOG_RETENTION_DAYS`).

## Add a check

Drop an executable script in `checks/`. It prints its section as Telegram
HTML (`<b>`, `<i>`, `<code>`, `<blockquote expandable>`), or nothing to skip.
Source `lib.sh` for `esc` (HTML escaping) and the `.env` values. Checks run
in name order.

## Security

What this tool can access on your server, before you install it:

- With Docker, Trivy runs in a container with the Docker socket, and with `/` mounted
  read-only for the OS package scan. The `:ro` on the socket does not restrict
  the Docker API: the image has full control over Docker, so root on the host.
- Trivy is pinned by digest (`TRIVY_IMAGE` in `lib.sh`), its binary by version
  and checksum (`TRIVY_VERSION`, `TRIVY_SHA256_*`), and `regctl` (saved in
  `bin/`) by version and checksum (`checks/10-images.sh`): a new release is never
  used until you change them there. The CVE database still updates by itself.
- `.env` holds the Telegram bot token: keep it readable by your user only.

## License

[MIT](LICENSE)
