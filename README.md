# Server infrastructure

This directory contains server maintenance scripts and an nginx Compose service.
Run scripts on the Docker host, as an account permitted to manage Docker and
read/write the configured directories. Docker access is effectively root access.
Dependencies: Bash, GNU findutils/coreutils (`realpath`, `timeout`, `mktemp`),
util-linux `flock`, Docker, and Compose v2 for deployment. Paths default to the
original host layout; override them explicitly on another machine. Unset variables
use defaults; explicitly empty variables are errors.

## Cleanup: preview first

```bash
cd /home/eruin/project/infra
RECORDINGS_DIR=/srv/storage/home_voice_recordings LOG_FILE="$PWD/cleanup.log" bash cleanup.sh --dry-run
# Review every printed path and the Docker actions before enabling deletion:
RECORDINGS_DIR=/srv/storage/home_voice_recordings LOG_FILE="$PWD/cleanup.log" bash cleanup.sh --apply
```

No argument also means `--dry-run`. Preview writes a log/lock and a temporary
manifest, but deletes no recordings and invokes no Docker command. `--apply`
permanently removes:

- Regular files named exactly `*.wav`, recursively under `RECORDINGS_DIR`, with
  GNU find `-mtime +WAV_RETENTION_DAYS` (default 7). Find rounds age down to whole
  24-hour periods: `+7` means at least eight days old, not merely older than seven.
  It does not follow nested symlinks or cross into another mounted filesystem.
- Dangling Docker images, of any age (`docker image prune -f`).
- The default Docker builder's dangling cache older than 168 hours
  (`docker builder prune -f --filter until=168h`). Docker pruning is daemon-wide;
  it is not restricted to this Compose project. Tagged images, containers and
  volumes are not selected by these commands.

Use `--apply --recordings-only` to enforce WAV retention without access to the
Docker daemon. With `--dry-run --recordings-only`, preview covers WAV files only.

Each matched/deleted path is shell-escaped for readable filenames containing
spaces or newlines. A file count goes to stdout and the log. Docker's actual
prune results/space totals go to the log; Docker has no equivalent prune preview,
so dry-run cannot promise a candidate count or byte total for it.

`RECORDINGS_DIR` must be an existing absolute directory. Canonicalization rejects
root and top-level directories, ancestors of the default recordings directory,
and the script/home directories and their ancestors. Explicit empty paths,
relative paths and invalid retention values are rejected before deletion. These
guards do not establish that an arbitrary custom directory contains recordings:
use a trusted tree that other users cannot replace or rename during cleanup.
The default recording directory remains `/srv/storage/home_voice_recordings`.

The default `LOG_FILE` is `/home/eruin/project/infra/cleanup.log`. A nonblocking
lock at `LOG_FILE.lock` prevents overlapping runs using that log. Use the same
log path for all invocations of this job; do not delete the lock file while a
job is running. New files use a private umask; existing log permissions remain
unchanged. Arrange log rotation separately.

Missing directories, traversal failures and missing Docker stop the job. A
traversal failure reports the partial file count and skips Docker pruning.
Other failures exit nonzero and report the log path on stderr for cron. Actions
already completed are not rolled back. Repeating `--apply` is safe for items
already removed.

## Certificate renewal

`bash renew_cert.sh` runs Certbot webroot renewal for `CERT_NAME`, checks the
running nginx configuration with `nginx -t`, then signals nginx to reload.
Certbot's successful no-renewal exit still triggers a checked reload, allowing
the next run to recover from a previously failed reload. Any failed step exits
nonzero, reports on stderr, and skips subsequent steps. This confirms that a
reload signal was accepted; it is not a remote TLS/expiry probe.

| Variable | Default |
| --- | --- |
| `LOG_FILE` | `/home/eruin/project/infra/renew_cert.log` |
| `NGINX_CONTAINER` | `eruin_nginx` |
| `LETSENCRYPT_DIR` | `/home/eruin/project/infra/nginx/letsencrypt` |
| `CERTBOT_WEBROOT` | `/home/eruin/project/infra/nginx/certbot` |
| `CERTBOT_IMAGE` | `certbot/certbot:v5.6.0` |
| `CERT_NAME` | `eruin.mooo.com` |
| `RENEW_TIMEOUT` | `45m` |

Bind sources must already exist and be absolute directories, with no commas in
their resolved paths. `--mount` fails on missing sources instead of creating
empty directories. The shared webroot must match nginx's `/var/www/certbot` and
HTTP port 80 must serve `/.well-known/acme-challenge/`. Existing account state,
certificates and keys are host prerequisites; none are shipped here.

Certbot drops all Linux capabilities and forbids gaining new privileges.
`RENEW_TIMEOUT` accepts a positive integer in seconds or with an `s`, `m` or `h`
suffix. The Docker client gets a 30-second forced-kill grace period; nginx check
and reload each have a 60-second timeout and 10-second grace. If renewal fails or
times out after creating a container, the exit handler attempts bounded removal
of only the container ID from that invocation's private cidfile. A failed
removal is reported for operator inspection; daemon failures may require manual
cleanup. The `LOG_FILE.lock` lock remains held through this cleanup.

Only `eruin.mooo.com` is renewed by default. nginx also loads the
`bamboo.community.mooo.com` certificate (including for the misspelled hostname).
If that server remains enabled, schedule another invocation with
`CERT_NAME=bamboo.community.mooo.com`, using the same log path to serialize
access to the shared certificate tree. The separate misspelled renewal lineage
is present but unused by the active nginx configuration; review it on the host
before retiring anything. No certificate lineage is deleted by this patch.

## Scheduling

No crontab or systemd unit is included in the supplied files. Existing host
schedules could not be inspected. These are optional cron examples, not installed
jobs (set an appropriate PATH including Docker in the crontab):

```cron
0 3 * * * /bin/bash /home/eruin/project/infra/cleanup.sh --apply
15 2,14 * * * /bin/bash /home/eruin/project/infra/renew_cert.sh
30 2,14 * * * CERT_NAME=bamboo.community.mooo.com /bin/bash /home/eruin/project/infra/renew_cert.sh
```

Existing cleanup schedules without `--apply` now perform previews. Enable
deletion only after reviewing a preview. Configure cron mail or equivalent
monitoring for stderr/nonzero exits. Avoid duplicate host renewal jobs.

## nginx and Compose

The nginx service publishes HTTP/HTTPS, redirects primary HTTP requests to HTTPS,
serves `/health` and ACME challenges, proxies `/voice/` to `home-voice-server:8001`
on Docker networks, and returns 404 for other primary HTTPS paths. Bamboo
hostnames serve HTTP challenges but reject other requests. nginx forwards the
client Authorization header; application authentication remains the backend's
responsibility. HTTPS security headers include HSTS, framing/content-type
protection and referrer/permissions policies, including on health and error
responses. The legacy browser XSS filter is disabled with `X-XSS-Protection: 0`.

Compose pins nginx to `1.30.4-alpine`, restarts it unless explicitly stopped,
forbids privilege escalation, and retains only CHOWN, SETUID, SETGID and
NET_BIND_SERVICE capabilities for the standard root master/worker startup.
Config, certificate and application data mounts are read-only. Version tags are
not immutable digests: review/pull the exact release and preferably record a
verified digest on the host. Image availability and container startup require
host validation; the local nginx tests use a separate 1.22.1 binary.

Before deployment, provision the host certificate/webroot directories and the
external networks `infra_bamboo_internal` and `server_default`. The voice service
must resolve on one of those networks. From the project directory, validate with:

```bash
docker compose config --quiet
docker compose run --rm --no-deps nginx nginx -t
docker compose up -d nginx
docker exec eruin_nginx nginx -t
```

`nginx/conf.d/locations.conf` is a dormant legacy snippet: active `nginx.conf`
does not include it. It references absent upstreams, variables and rate-limit
zones; do not enable it without an application-specific review. Its uploads,
frontend and backend routes are not active in the current service.

## Remote router administration

From a trusted client connected to the tailnet, open an SSH session to this server
using its Tailscale IP or MagicDNS name. This requires existing SSH access for
your server account and `sudo` permission to run `router-access`. Use the server's
Tailscale address in place of `SERVER_TAILNET_ADDRESS`.

```bash
ssh -S none -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:18081:192.168.0.1:80 eruin@SERVER_TAILNET_ADDRESS
```

In that SSH session, allow new connections from the server to the router's
management port for ten minutes:

```bash
sudo /usr/local/sbin/router-access open
```

Open `http://127.0.0.1:18081/` in the client browser and sign in with the router's
admin account. The browser port is bound to the client's loopback interface. The
SSH tunnel encrypts traffic to the server, and the server reaches the router over
HTTP on the LAN. The tunnel works independently of the client's exit node setting.

When finished, close the browser tab, run `sudo /usr/local/sbin/router-access close`
in the SSH session, and exit SSH to tear down existing tunneled connections. The
firewall timeout applies to new connections. If changing WAN or LAN addressing
could interrupt access to the server, make those changes with local access available.

## Offline tests

```bash
python3 -m unittest discover -s tests -v
bash -n cleanup.sh renew_cert.sh
shellcheck cleanup.sh renew_cert.sh
```

The Python suite uses fake Docker commands and temporary files inside the
workspace. It additionally runs nginx configuration/HTTP/TLS checks over local
Unix sockets if nginx and OpenSSL are installed, and parses Compose if PyYAML is
installed. Missing optional dependencies are reported as skips. No Docker daemon,
network access, real certificates, account state or production services are used.
