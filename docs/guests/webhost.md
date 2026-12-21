# Local web host with Tailscale Serve or Funnel

Run a containerized web app inside a dedicated unprivileged LXC published over
HTTPS through Tailscale Serve or Tailscale Funnel. Example tree:
[examples/guests/webhost](../../examples/guests/webhost).

This profile isolates one web app on its own Tailscale node so sharing the node
with friends or enabling Funnel never exposes the exit-node CT or other LAN
services. Unlike other LXC profiles, `webhost` enables `keyctl=1,nesting=1` on
the unprivileged container so Docker Compose runs beside `tailscaled`.

## State layout

The CT root is disposable. Durable state lives on the host bind mount at
`/var/lib/blue-zone/guests/<vmid>/webhost`, mounted to `/var/lib/webhost`
inside the CT:

```text
/var/lib/webhost/
  tailscale/                 mode 0700, target of /var/lib/tailscale symlink
  app/                       mode 0700
    docker-compose.yaml      mode 0644
    app.env                  mode 0600
  data/                      durable container volumes such as SQLite files
  src/                       synced build context when webhost.source_dir is set
```

Keeping Tailscale state under `/var/lib/webhost/tailscale` preserves node
identity, Let's Encrypt certificates, and Tailscale Node Sharing grants across
`guest --force` rootfs rebuilds.

## 1. Stage the guest config

Pick an unused VMID and static LAN IP on the target Proxmox host, copy the
example tree into `${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}`, and lock down
both secret files:

```bash
pve="pve-node"
vmid=105
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/${pve}/guests/${vmid}"
cp -a examples/guests/webhost/. "${home}/hosts/${pve}/guests/${vmid}/"
chmod 0600 \
  "${home}/hosts/${pve}/guests/${vmid}/webhost/secrets.env" \
  "${home}/hosts/${pve}/guests/${vmid}/webhost/app.env"
```

## 2. Configure the four files

Edit each file under `${home}/hosts/${pve}/guests/${vmid}/`.

### `config.json`

Set real `name`, `bridge`, `ip`, `gateway`, `state_path`, and the `webhost`
object fields:

- `port`: loopback TCP port published by the app container, default `4173`.
- `health_path`: loopback HTTP path probed by `webhost_health`, default
  `/api/health`.
- `mode`: `serve` or `funnel`, default `serve`.
- `source_dir`: optional absolute path to a local repo containing a
  `Dockerfile`. When set, `guest` rsyncs the directory to `/var/lib/webhost/src`
  and runs `docker compose up -d --build --remove-orphans` after CT SSH comes
  up, excluding `.git`, `node_modules`, `dist`, `.env`, `.env.*`, and `data`.
- `data_owner`: optional `uid:gid` string, such as `1000:1000`, applied to
  `/var/lib/webhost/data` with mode `0750` for non-root containers.

### `webhost/secrets.env`

Set `TS_AUTHKEY` to a Tailscale auth key. Keep provisioning secrets in this
file so the application container never receives `TS_AUTHKEY`. Leave the node
untagged when using Tailscale Node Sharing; set
`TS_EXTRA_ARGS=--advertise-tags=tag:app` only when gating access through
intra-tailnet ACLs instead of Node Sharing.

### `webhost/docker-compose.yaml`

Publish the service port only on `127.0.0.1`, mount `/var/lib/webhost/data` for
durable storage, load `app.env` through `env_file`, and keep a fixed bridge
subnet so the gateway IP stays deterministic.

For a prebuilt registry image, set `image:` as shown in
[examples/guests/webhost/webhost/docker-compose.yaml](../../examples/guests/webhost/webhost/docker-compose.yaml).
For a local app built on the CT via `webhost.source_dir`, point `build.context`
at `/var/lib/webhost/src`:

```yaml
services:
  app:
    build:
      context: /var/lib/webhost/src
    image: local-web-app:local
    restart: unless-stopped
    env_file:
      - app.env
    volumes:
      - /var/lib/webhost/data:/app/data
    ports:
      - "127.0.0.1:4173:4173"
    networks:
      - webhost

networks:
  webhost:
    driver: bridge
    ipam:
      config:
        - subnet: 172.30.0.0/24
          gateway: 172.30.0.1
```

### `webhost/app.env`

Set runtime application environment variables, OAuth credentials, allowlists,
and database paths. Keep mode `0600`. When the container runs on a Docker
bridge network, `docker-proxy` forwards loopback requests from the bridge
gateway rather than `127.0.0.1`, so set `TRUSTED_PROXY_IPS` to the bridge
gateway IP, such as `172.30.0.1`, for accurate `X-Forwarded-For` handling and
per-IP rate limiting.

## 3. Configure Tailscale and OAuth

- Enable MagicDNS and HTTPS certificates in the Tailscale admin console.
- Enable Funnel in the Tailscale admin console if `webhost.mode` is `funnel`.
- If the app uses OAuth, register its exact callback URL on the node's stable
  HTTPS hostname, such as `https://<name>.<tailnet>.ts.net/api/auth/callback`.

## 4. Dry run, provision, and verify

Run a dry run first, then provision the CT, sync or build the Compose stack,
and configure Tailscale Serve or Funnel:

```bash
./scripts/bin/blue-zone.sh guest "${pve}" "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest "${pve}" "${vmid}"
./scripts/bin/blue-zone.sh health
```

If `webhost.mode` is `serve`, share the node from the Tailscale admin console
to each invited user's Tailscale account.

Confirm from a client:

- Connecting to the CT LAN IP on the configured app port is refused.
- `https://<name>.<tailnet>.ts.net` loads over HTTPS.
- `tailscale funnel status` inside the CT matches `webhost.mode`.

## Serve versus Funnel

Set `webhost.mode` in `config.json` to choose how the node publishes port 443:

- `serve`: default. Private to the tailnet and users invited through Tailscale
  Node Sharing. Unreachable from the public internet.
- `funnel`: public HTTPS on `https://<name>.<tailnet>.ts.net` so invited users
  need no Tailscale client. Requires application-level authentication,
  allowlisting, and rate limiting.

Switch modes at any time by changing `webhost.mode` in `config.json` and
re-running `guest`. The `*.ts.net` hostname stays unchanged, so `app.env` and
OAuth redirect URIs need no edits.

## Day-to-day operations

Redeploy after editing `docker-compose.yaml`, `app.env`, `webhost.mode`, or
code under `webhost.source_dir`:

```bash
./scripts/bin/blue-zone.sh guest "${pve}" "${vmid}"
```

Use `--force` only to rebuild the disposable CT rootfs while preserving
`/var/lib/blue-zone/guests/<vmid>/webhost`:

```bash
./scripts/bin/blue-zone.sh guest "${pve}" "${vmid}" --force
```

Inspect container logs over SSH with the derived config and shared lab key:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
ssh -F "${home}/ssh/config" -i "${home}/ssh/blue-zone_ed25519" "root@web-host" \
  'docker compose -f /var/lib/webhost/app/docker-compose.yaml logs -f'
```

Run power control and backups:

```bash
./scripts/bin/blue-zone.sh guest "${pve}" "${vmid}" restart
./scripts/bin/blue-zone.sh backup "${pve}" "${vmid}"
```

## Hosting multiple websites

Create one `webhost` guest directory per website with its own VMID, static LAN
IP, `name`, and `state_path`. Each CT gets an isolated `*.ts.net` hostname,
independent `serve` versus `funnel` mode, separate Tailscale Node Sharing list,
and separate `app.env` secrets.
