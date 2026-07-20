# blue-zone

blue-zone is a Bash CLI for a small Proxmox environment. It provisions a
managed Debian guest, installs Docker service files, hardens the Proxmox node,
configures Tailscale and built-in notifications, and creates local backups.

Operator identity, addresses, SSH keys, and backup output stay outside the
checkout.

## Requirements

Workstation:

- Bash 3.2 or newer
- jq
- OpenSSH
- rsync
- find
- Docker with the Compose plugin for validation
- Bats, ShellCheck, and shfmt for development

Proxmox node:

- Proxmox `qm` and `pvesh`
- wget
- libguestfs-tools
- jq
- curl for Tailscale install

Guest baseline is Debian 12 bookworm amd64 with Docker Compose on the guest.

`pve_host` and `name` must be OpenSSH `Host` aliases, never IP addresses.
Each alias must set `HostName` in SSH config. The Proxmox alias must connect as
`root` with an SSH key and `BatchMode`. Guest work uses the configured guest
account with passwordless remote `sudo -n`, which provision creates.

## Private configuration

The default workstation tree is:

```text
~/.blue-zone/
  ssh/blue-zone_ed25519
  ssh/blue-zone_ed25519.pub
  backups/<epoch>/
  proxmox/
    secrets.env
    notifications.json
  guests/<vmid>/
    guest.json
    backup-paths.json
    <service>/secrets.env
```

Set `BLUE_ZONE_HOME` to replace `~/.blue-zone`. Shared managed guest keys live
under `<home>/ssh/`. Put a key under `guests/<vmid>/ssh/` only when that key is
for one guest, then point OpenSSH `IdentityFile` there.

Create config from the public example tree:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
mkdir -p "${home}"
cp -a config/example/. "${home}/"
chmod 0600 \
  "${home}/proxmox/secrets.env" \
  "${home}/guests/100/frigate/secrets.env" \
  "${home}/guests/100/tailscale/secrets.env"
```

Edit those copies. Set `pve_host` and `name` to OpenSSH `Host` aliases that
define `HostName`, `User`, and `IdentityFile` in `~/.ssh/config`. Guest
`ip` and `gateway` may still use documentation addresses such as
`203.0.113.10`. Do not put operator config in the checkout.

Managed guests start at boot (`onboot=1`). Template 9000 is baked lean: 1 GiB
RAM, 1 core, and the cloud image grown by 8 GiB. An existing larger template
is not resized; destroy and recreate that template if you want the new size.

Root on Proxmox and on the guest is key-only and passwordless. The guest
service account uses an SSH key.

Example SSH config:

```text
Host pve-node
  HostName 203.0.113.10
  User root
  IdentityFile ~/.ssh/your-pve-key

Host guest-node
  HostName 203.0.113.50
  User blue-zone
  IdentityFile ~/.blue-zone/ssh/blue-zone_ed25519
```

The generated shared guest key defaults to:

```text
~/.blue-zone/ssh/blue-zone_ed25519
```

`SSH_KEYS_DIR` can override that directory for tests and controlled automation.
`BACKUPS_DIR` can override the backup output directory.

Every completed backup contains `manifest.json` with the epoch and source
paths. See [docs/restore.md](docs/restore.md) before relying on a backup.

## Commands

Start with dry runs:

```bash
./scripts/bin/blue-zone.sh proxmox setup pve-node --dry-run
./scripts/bin/blue-zone.sh guest 100 --dry-run
./scripts/bin/blue-zone.sh install 100 --forgejo --frigate --tailscale --dry-run
./scripts/bin/blue-zone.sh backup 100 --dry-run
```

Run changes:

```bash
./scripts/bin/blue-zone.sh proxmox setup pve-node
./scripts/bin/blue-zone.sh guest 100
./scripts/bin/blue-zone.sh install 100 --forgejo --frigate --tailscale
./scripts/bin/blue-zone.sh compose 100 create
./scripts/bin/blue-zone.sh compose 100 logs frigate
./scripts/bin/blue-zone.sh backup 100
```

Destroy only the configured guest:

```bash
./scripts/bin/blue-zone.sh guest 100 --destroy
```

Destroy checks the exact configured name, the `blue-zone` tag, and template
status on the node. A missing guest is success. Query errors, unmanaged guests,
name mismatches, and templates fail closed.

Guests and templates without the managed tag are never adopted. Audit and
handle such resources by hand before use.

`--force` runs the same guarded destroy before provisioning. It cannot target
a second VMID.

## Proxmox node setup

`proxmox setup <pve_host>` reads `~/.blue-zone/proxmox/` and runs:

1. Node harden: chrony, SMART, SSH key-only drop-in, sysctl baseline, daily
   `/etc/pve` config backup, KVM readiness, and host `qemu-guest-agent` when
   the node itself is a VM.
2. Tailscale install and `tailscale up` with `TS_AUTHKEY`.
3. Built-in Proxmox SMTP notifications from `notifications.json` and SMTP
   fields in `secrets.env` via `pvesh`.

Put `TS_AUTHKEY`, `SMTP_PASSWORD`, and optional `SMTP_USERNAME` /
`TS_EXTRA_ARGS` in `proxmox/secrets.env`. Example mailto values use
`alerts@example.test` only; replace them with your addresses.

Harden skips risky auto-lock steps such as firewall or 2FA changes.

## Data disk behavior

`data_disk` is optional. It must name an absolute device below `/dev`, be
unmounted on the node, and contain a filesystem UUID.

Provisioning compares the resolved device identity exactly. It does not format
the device. A newly cloned guest gets the device only after all preflight
checks pass. Cleanup and destroy detach `scsi2` before deleting a guest that
was created or selected by this tool.

## Services

Each supported service owns its own directory:

```text
config/service/<name>/docker-compose.yaml
config/service/<name>/  # other service-specific files
```

The examples include Forgejo, Frigate with two generic cameras, and Tailscale.
Frigate uses the official standard `ghcr.io/blakeblackshear/frigate:stable`
image and the basic Docker Compose layout from its installation guide.

Workstation environment variables do not reach Compose over SSH. Each service
Compose run uses that service's staging directory as the project directory, so
a guest `secrets.env` next to that service's compose file is loaded for that
service.

Install pushes every file below `~/.blue-zone/guests/<vmid>/<service>/` onto
the guest at the matching path below `/opt/blue-zone/data/<service>/`. No local
override directory means nothing extra is pushed for that service.

Frigate camera URLs are secrets. Copy the tracked example, fill full quality
and low resolution RTSP URLs for each camera, then install:

```bash
vmid=100
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
mkdir -p "${home}/guests/${vmid}/frigate"
cp config/example/guests/100/frigate/secrets.env \
  "${home}/guests/${vmid}/frigate/secrets.env"
chmod 600 "${home}/guests/${vmid}/frigate/secrets.env"
```

```bash
FRIGATE_CAMERA_1_URL=rtsp://viewer:CHANGEME@cam1.example.test/stream
FRIGATE_CAMERA_1_SUB_URL=rtsp://viewer:CHANGEME@cam1.example.test/stream_sub
FRIGATE_CAMERA_2_URL=rtsp://viewer:CHANGEME@cam2.example.test/stream
FRIGATE_CAMERA_2_SUB_URL=rtsp://viewer:CHANGEME@cam2.example.test/stream_sub
```

Tracked `config.yaml` uses those env vars as-is. No path rewriting.
It copies each full quality stream directly into one day of recordings.
go2rtc remuxes the same streams for high quality live view without
transcoding. CPU detection tracks people, cats, and dogs at 5 FPS. Frigate
decodes only the small substreams for detection.

```bash
make deploy VMID=100 SERVICE=frigate
```

Install always overwrites a destination file that already exists. Without
`--force` it asks first on stderr; answer `y` or `yes` on stdin to proceed.
`--force` skips that prompt.

On first boot with no users, Frigate prints an admin password to the container
log. Read it with:

```bash
./scripts/bin/blue-zone.sh compose 100 logs frigate
```

Log in as `admin` with that password, then set your own under Settings > Users.
Tracked config keeps `auth.reset_admin_password: false` so later starts keep
your password. Set it true only to recover a lost password, reinstall, recreate
the container, read the new password from the log, then set it false again.

The CPU detector is practical with KVM and low resolution substreams, but it
still adds load. Camera-specific motion masks and zones can reduce false
detections and unnecessary inference.

When Tailscale runs on the Proxmox host after `proxmox setup`, Serve can publish
Frigate without installing Tailscale in the guest. Frigate port `8971` uses a
self-signed certificate, so use Tailscale's `https+insecure` backend scheme:

```bash
vmid=100
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
config="${home}/guests/${vmid}/guest.json"
pve_host="$(jq -r '.pve_host' "${config}")"
frigate_ip="$(jq -r '.ip | split("/")[0]' "${config}")"
ssh "${pve_host}" tailscale serve reset
ssh "${pve_host}" tailscale serve --bg \
  "https+insecure://${frigate_ip}:8971"
ssh "${pve_host}" tailscale serve status
```

`--bg` persists the Serve configuration across daemon and host restarts.
Access remains tailnet-only; use Tailscale grants or ACLs to limit which
members can reach the host. Reset removes every existing Serve mapping on that
host, so omit it when other mappings must remain.

For a Tailscale exit-node guest, set `ip` and `gateway` in `guest.json`, put
`TS_AUTHKEY` and `TS_EXTRA_ARGS=--advertise-exit-node` in
`guests/<vmid>/tailscale/secrets.env`, then:

```bash
vmid=101
./scripts/bin/blue-zone.sh guest "${vmid}"
./scripts/bin/blue-zone.sh install "${vmid}" --tailscale --force
./scripts/bin/blue-zone.sh compose "${vmid}" create tailscale
./scripts/bin/blue-zone.sh compose "${vmid}" logs tailscale
```

Install stages IP forwarding under `/etc/sysctl.d/99-blue-zone-tailscale.conf`
and applies it. Compose uses host networking, `TS_USERSPACE=false`, and
`TS_AUTHKEY` / `TS_EXTRA_ARGS` from `secrets.env`. State under
`/opt/blue-zone/data/tailscale` keeps the node signed in across restarts.

Install stages each selected service under `/opt/blue-zone/data/<name>/` on
the guest, with `docker-compose.yaml` next to that service's data and config.
On the guest, `~/blue-zone` symlinks to `/opt/blue-zone/data`, a shortcut into
that same tree for anyone who logs in directly. The `compose` command
creates, destroys, starts, stops, restarts, or tails one named service, or every
installed service, through the same SSH transport as other guest work.
`create` builds the container if missing then starts it; `destroy` removes
it; `start`, `stop`, and `restart` act on an existing container without
creating or removing it. `compose logs` needs a service name. Provisioned VMs
start with the Proxmox host, Docker starts with the guest, and services use
Compose restart policies.

Make targets route to the CLI:

```bash
make deploy VMID=100 SERVICE=frigate
make create VMID=100
make logs VMID=100 SERVICE=frigate
make stop VMID=100
make start VMID=100
make restart VMID=100 SERVICE=frigate
make destroy VMID=100
```

## Verification

Run the full local gate:

```bash
make check
```

This runs formatting, ShellCheck, and Bats.

No command in the test suite contacts a Proxmox node or destroys a VM.

## Project documents

- [Architecture](docs/architecture.md)
- [Restore guide](docs/restore.md)

Licensed under MIT. See [LICENSE](LICENSE).
