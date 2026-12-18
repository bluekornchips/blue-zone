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
```

Keeping Tailscale state under `/var/lib/webhost/tailscale` preserves node
identity, Let's Encrypt certificates, and Tailscale Node Sharing grants across
`guest --force` rootfs rebuilds.

## Create the guest

Copy the example tree and lock down both secret files:

```bash
vmid=105
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/pve-node/guests/${vmid}"
cp -a examples/guests/webhost/. "${home}/hosts/pve-node/guests/${vmid}/"
chmod 0600 \
  "${home}/hosts/pve-node/guests/${vmid}/webhost/secrets.env" \
  "${home}/hosts/pve-node/guests/${vmid}/webhost/app.env"
```

Edit four files under `${home}/hosts/pve-node/guests/${vmid}/`:

- `config.json`: set real `name`, `bridge`, `ip`, `gateway`, `state_path`, and
  the `webhost` object fields `port`, `health_path`, and `mode`.
- `webhost/secrets.env`: set `TS_AUTHKEY`. Keep provisioning secrets here so
  the app container never receives `TS_AUTHKEY`. Leave the node untagged when
  using Tailscale Node Sharing; set `TS_EXTRA_ARGS=--advertise-tags=tag:app`
  only for intra-tailnet ACLs.
- `webhost/docker-compose.yaml`: set the container image, publish the app port
  only on `127.0.0.1`, mount `/var/lib/webhost/data`, and keep a fixed bridge
  subnet so the gateway IP stays predictable.
- `webhost/app.env`: set application secrets and OAuth settings, and pin
  `TRUSTED_PROXY_IPS` to the Compose bridge gateway IP, such as `172.30.0.1`,
  because `docker-proxy` forwards loopback requests from that gateway rather
  than `127.0.0.1`.

Enable MagicDNS and HTTPS certificates in the Tailscale admin console. Register
any OAuth callback URL using the node's stable HTTPS hostname, for example
`https://web-host.tail12345.ts.net/api/auth/callback`.

Run a dry run, then provision:

```bash
./scripts/bin/blue-zone.sh guest pve-node 105 --dry-run
./scripts/bin/blue-zone.sh guest pve-node 105
```

## Serve versus Funnel

Set `webhost.mode` in `config.json` to choose how the node publishes port 443:

- `serve`: default. Private to the tailnet and friends invited through
  Tailscale Node Sharing from the Tailscale admin console. The URL is
  unreachable from the public internet.
- `funnel`: public HTTPS on `https://<node>.<tailnet>.ts.net` so invited users
  need no Tailscale client. Requires enabling Funnel in the Tailscale admin
  console and strong application-level authentication, allowlisting, and rate
  limiting.

Switch modes at any time by changing `webhost.mode` in `config.json` and
re-running `guest`. The `*.ts.net` hostname stays unchanged, so `app.env` and
OAuth redirect URIs need no edits.

## Operations and verification

Re-running `guest` pushes updated `docker-compose.yaml` and `app.env`, runs
`docker compose up -d --remove-orphans`, and reapplies Serve or Funnel without
rebuilding the CT:

```bash
./scripts/bin/blue-zone.sh guest pve-node 105
```

Inspect container logs over SSH with the derived config and shared lab key:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
ssh -F "${home}/ssh/config" -i "${home}/ssh/blue-zone_ed25519" root@web-host \
  'docker compose -f /var/lib/webhost/app/docker-compose.yaml logs -f'
```

Run health checks and backups:

```bash
./scripts/bin/blue-zone.sh health
./scripts/bin/blue-zone.sh backup pve-node 105
```

Confirm that the CT LAN IP refuses the configured app port, that
`https://<node>.<tailnet>.ts.net` loads over HTTPS, and that
`tailscale funnel status` matches `webhost.mode`.
