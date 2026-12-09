# docker-nginx-ssl-stack

[![ci](https://github.com/riccardocosta-dev/docker-nginx-ssl-stack/actions/workflows/ci.yml/badge.svg)](https://github.com/riccardocosta-dev/docker-nginx-ssl-stack/actions/workflows/ci.yml)
![Docker Compose](https://img.shields.io/badge/docker-compose-2496ED?logo=docker&logoColor=white)
![Nginx](https://img.shields.io/badge/nginx-reverse%20proxy-009639?logo=nginx&logoColor=white)
![Let's Encrypt](https://img.shields.io/badge/Let's%20Encrypt-auto%20SSL-003A70?logo=letsencrypt&logoColor=white)
![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)

**Production-ready Docker Compose stack: Nginx reverse proxy with automatic HTTPS (Let's Encrypt), a sample app, and automated volume backups with rotation.**

Point a domain to your server, set two variables, run `docker compose up -d` and your app is online over HTTPS in about a minute. Certificates renew automatically. Adding more sites is just a matter of adding containers with two environment variables.

![Demo app served over HTTPS](docs/screenshots/app-https.svg)

---

## Architecture

```text
                    Internet
                       │  :80 / :443
              ┌────────▼─────────┐        watches Docker events,
              │   nginx-proxy    │◄────── generates vhost configs
              │ (reverse proxy)  │
              └────────┬─────────┘
                       │  proxy network         ┌──────────────────┐
         ┌─────────────┼──────────────┐         │  acme-companion  │
         │             │              │         │ issues & renews  │
   ┌─────▼─────┐ ┌─────▼─────┐  ┌─────▼─────┐   │ Let's Encrypt    │
   │    app    │ │ your app 2│  │ your app 3│   │ certificates     │
   │ (Flask +  │ │           │  │           │   └──────────────────┘
   │  SQLite)  │ └───────────┘  └───────────┘
   └─────┬─────┘
         │ app-data volume  ──► scripts/backup-volumes.sh ──► backups/ (rotated)
```

| Service | Image | Role |
|---------|-------|------|
| `nginx-proxy` | `nginxproxy/nginx-proxy:1.11` | Reverse proxy, auto-configured from container env vars, HTTP→HTTPS redirect, HSTS |
| `acme-companion` | `nginxproxy/acme-companion:2.8` | Obtains and renews Let's Encrypt certificates automatically |
| `app` | built from [`app/`](app) | Demo Flask app (visit counter in SQLite) running as non-root, read-only filesystem |

## Features

- **Automatic HTTPS**: certificates issued on first start and renewed before expiry, zero manual steps
- **Multi-site ready**: any container with `VIRTUAL_HOST` + `LETSENCRYPT_HOST` on the `proxy` network gets its own HTTPS vhost
- **Hardened containers**: non-root user, `read_only` root filesystem, `no-new-privileges`, healthcheck, log rotation
- **Backups with rotation**: archives every volume, verifies integrity (`gzip -t`), stores SHA-256 checksums, keeps the last *N*
- **Consistent snapshots**: optional `--pause` freezes the containers using a volume for the few seconds the archive takes
- **Tested restore**: `restore-volume.sh` refuses archives whose checksum does not match
- **CI**: ShellCheck, compose validation, backup/restore test suite and an app smoke test on every push
- **Dependabot**: keeps image tags, Python packages and Actions up to date

## Requirements

- A Linux server with **Docker Engine 24+** and the **Compose plugin** (`docker compose version`)
- A **domain or subdomain** with an `A` (and optionally `AAAA`) record pointing to the server
- Ports **80 and 443** open (e.g. `sudo ufw allow 80/tcp && sudo ufw allow 443/tcp`)

> New server? Secure it first with [linux-server-hardening](https://github.com/riccardocosta-dev/linux-server-hardening).

## Quick start

```bash
git clone https://github.com/riccardocosta-dev/docker-nginx-ssl-stack.git
cd docker-nginx-ssl-stack

cp .env.example .env
nano .env            # set DOMAIN and LETSENCRYPT_EMAIL

docker compose up -d --build
docker compose logs -f acme-companion   # watch the certificate being issued
```

Open `https://your-domain` and you should see the demo app with a valid certificate.

> **Tip:** while experimenting, uncomment `ACME_CA_URI` in `.env` to use the Let's Encrypt **staging** CA and avoid hitting production rate limits.

### Common commands

```bash
make up        # build and start
make ps        # status and health
make logs      # follow logs
make backup    # back up all volumes now
make test      # run the backup/restore test suite
make down      # stop (volumes are kept)
```

## Adding another site

Put any web container on the `proxy` network with these variables, in this or another compose file:

```yaml
services:
  blog:
    image: ghost:5-alpine
    environment:
      VIRTUAL_HOST: blog.example.com
      VIRTUAL_PORT: "2368"
      LETSENCRYPT_HOST: blog.example.com
    networks: [proxy]

networks:
  proxy:
    external: true
```

nginx-proxy picks it up within seconds and acme-companion requests the certificate.

## Backups

[`scripts/backup-volumes.sh`](scripts/backup-volumes.sh) backs up every volume of the Compose project (or the ones you choose) into one folder per volume:

```text
backups/
├── backup.log
├── webstack_app-data/
│   ├── webstack_app-data-20261127-030000.tar.gz
│   └── webstack_app-data-20261127-030000.tar.gz.sha256
└── webstack_certs/
    └── ...
```

```text
Usage: backup-volumes.sh [options]
  -p, --project NAME     Compose project whose volumes are backed up (default: webstack)
  -v, --volume NAME      Back up this volume (repeatable)
  -x, --exclude NAME     Skip this volume (repeatable)
  -d, --dest DIR         Destination directory (default: ./backups)
  -k, --keep N           Archives to keep per volume (default: 7)
      --pause            Pause containers using a volume while it is archived
  -l, --log-file PATH    Log file (default: <dest>/backup.log)
  -n, --dry-run          Show what would happen, change nothing
```

### Schedule it with cron

```bash
sudo crontab -e
# Every night at 03:00, keep two weeks of backups
0 3 * * * /opt/docker-nginx-ssl-stack/scripts/backup-volumes.sh --dest /var/backups/webstack --keep 14 --pause
```

Copy the backup folder off the server too (a backup on the same disk is not a backup). The [`folder_backup.py`](https://github.com/riccardocosta-dev/python-automation-toolkit) script in my automation toolkit uploads it to S3-compatible storage or SFTP.

### Example output

```text
2026-11-27 03:00:01 [INFO] Backing up 3 volume(s) to /var/backups/webstack (keep 14, pause: true)
2026-11-27 03:00:01 [INFO] Paused container 3f9c2a1b7d4e (uses webstack_acme)
2026-11-27 03:00:01 [INFO] Unpaused container 3f9c2a1b7d4e
2026-11-27 03:00:01 [OK] webstack_acme -> webstack_acme-20261127-030001.tar.gz (4.0K, 0s)
2026-11-27 03:00:01 [INFO] Paused container 3f9c2a1b7d4e (uses webstack_app-data)
2026-11-27 03:00:02 [INFO] Unpaused container 3f9c2a1b7d4e
2026-11-27 03:00:02 [OK] webstack_app-data -> webstack_app-data-20261127-030001.tar.gz (296K, 1s)
2026-11-27 03:00:02 [INFO] Paused container 3f9c2a1b7d4e (uses webstack_certs)
2026-11-27 03:00:02 [INFO] Unpaused container 3f9c2a1b7d4e
2026-11-27 03:00:02 [OK] webstack_certs -> webstack_certs-20261127-030001.tar.gz (4.0K, 0s)
2026-11-27 03:00:02 [INFO] Done. Total backup size: 336K
```

### Restore

```bash
docker compose stop app
./scripts/restore-volume.sh backups/webstack_app-data/webstack_app-data-20261127-030000.tar.gz webstack_app-data
docker compose start app
```

The checksum is verified first, and the script refuses to run while containers still use the volume.

![Backup and restore](docs/screenshots/backup-restore.svg)

## Testing

The backup and restore logic is covered by an end-to-end test that runs against a fake `docker` CLI, so it works anywhere (including CI) without a Docker daemon:

```text
$ ./tests/test-backup.sh
dry-run
  PASS dry-run creates nothing
backup + rotation
  PASS keeps 2 archives for app-data
  PASS keeps 2 archives for certs
  PASS one checksum per archive
  PASS checksums verify
  PASS log file written
exclude + pause
  PASS excluded volume not archived
  PASS container paused
  PASS container unpaused
restore
  PASS data restored
  PASS nested data restored
restore refuses corrupted archive
  PASS checksum mismatch detected

12 passed, 0 failed
```

## Security notes

- nginx-proxy and acme-companion need **read-only** access to the Docker socket to watch containers. For stricter setups, put a [docker-socket-proxy](https://github.com/Tecnativa/docker-socket-proxy) in front of it.
- `.env` is git-ignored: never commit real domains, e-mails or credentials.
- Security headers (`X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`) are set by the app; nginx-proxy adds HSTS once HTTPS is active.

## Troubleshooting

| Symptom | Check |
|---------|-------|
| Certificate not issued | `docker compose logs acme-companion`; DNS must already point to the server and port 80 must be reachable |
| `502 Bad Gateway` | `docker compose ps`: is `app` healthy? Is `VIRTUAL_PORT` correct? |
| Rate limit errors | Use the staging CA (`ACME_CA_URI`) until everything works |
| Changes in `nginx/conf.d` ignored | `docker compose restart nginx-proxy` |

## Related projects

- [vps-setup-checklist](https://github.com/riccardocosta-dev/vps-setup-checklist): full VPS setup guide (this stack is step 7)
- [linux-server-hardening](https://github.com/riccardocosta-dev/linux-server-hardening): secure the server before deploying
- [python-automation-toolkit](https://github.com/riccardocosta-dev/python-automation-toolkit): uptime alerts on Telegram and off-site backups

## Need help deploying your app?

I deploy web apps with Docker, Nginx and HTTPS on VPS (Hetzner, DigitalOcean, OVH, AWS Lightsail...), including backups and monitoring.
Contact me on [Fiverr](https://www.fiverr.com/matrix0393) or [Upwork](https://www.upwork.com/freelancers/~01a4c7bf7079392d3d).

## License

[MIT](LICENSE)
