# blue-zone

blue-zone is a Bash CLI for a small Proxmox environment. It provisions managed
guests, installs Docker service files, hardens the Proxmox node, configures
Tailscale and built-in notifications, and creates local backups.

Supported guest profiles:

- Debian service guest, example VMID 100
- Unprivileged Tailscale LXC exit node and LAN subnet router, example VMID 101
- Unprivileged NVIDIA LM Studio LXC, example VMID 102
- Rebuildable OPNsense router from a golden template, example VMID 200

Operator identity, addresses, SSH keys, and backup output stay outside the
checkout.

## Requirements

Workstation:

- Bash 3.2 or newer
- jq
- OpenSSH
- rsync
- find
- curl and age for OPNsense API backups
- Docker with the Compose plugin for validation
- Bats, ShellCheck, and shfmt for development

Proxmox node:

- Proxmox `qm`, `pct`, and `pvesh`
- wget
- libguestfs-tools
- jq
- curl for Tailscale install
- genisoimage or mkisofs for OPNsense config restore

Guest baseline for Debian VM profiles is Debian 12 bookworm amd64 with Docker
Compose on the guest. LXC profiles use unprivileged Debian containers. OPNsense
uses a separate FreeBSD lifecycle.

`pve_host` and `name` must be OpenSSH `Host` aliases, never IP addresses.
Each alias must set `HostName` in SSH config. The Proxmox alias must connect as
`root` with an SSH key and `BatchMode`. Linux guests connect as `root` with the
managed key at `~/.blue-zone/ssh/blue-zone_ed25519`. Set `IdentityFile` in SSH
config when you use a non-default key path.

## Private configuration

The default workstation tree is:

```text
~/.blue-zone/
  backups/<epoch>/
  proxmox/
    secrets.env
    notifications.json
  guests/<vmid>/
    guest.json
    backup-paths.json
    <service>/secrets.env
    opnsense/secrets.env
    opnsense/config.xml.age
```

Set `BLUE_ZONE_HOME` to replace `~/.blue-zone`.

Create config from the public example tree:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
mkdir -p "${home}"
cp -a config/example/. "${home}/"
chmod 0600 \
  "${home}/proxmox/secrets.env" \
  "${home}/guests/100/frigate/secrets.env" \
  "${home}/guests/101/tailscale/secrets.env" \
  "${home}/guests/200/opnsense/secrets.env"
```

Edit those copies. Set `pve_host` and `name` to OpenSSH `Host` aliases that
define `HostName` and `User` in `~/.ssh/config`. For debian and LXC guests,
SSH `User` must be `root`. Guest `ip` and
`gateway` may still use documentation addresses such as `203.0.113.10`. Do
not put operator config in the checkout.

Managed guests start at boot (`onboot=1`). Template 9000 is baked lean: 1 GiB
RAM, 1 core, and the cloud image grown by 8 GiB. An existing larger template
is not resized; destroy and recreate that template if you want the new size.

LXC profiles keep a disposable root on `local-lvm` and persist only profile
state under `/var/lib/blue-zone/guests/<vmid>/<profile>` on the Proxmox host.
OPNsense stays a rebuildable FreeBSD VM; FreeBSD cannot run in LXC.

Root on Proxmox is key-only. Debian and LXC guests use key-only root SSH with
the managed workstation key at `~/.blue-zone/ssh/blue-zone_ed25519`. Provision
installs that public key during guest create.

Example SSH config:

```text
Host pve-node
  HostName 203.0.113.10
  User root
  IdentityFile ~/.ssh/your-pve-key

Host guest-node
  HostName 203.0.113.50
  User root
  IdentityFile ~/.blue-zone/ssh/blue-zone_ed25519

Host exit-node
  HostName 203.0.113.51
  User root
  IdentityFile ~/.blue-zone/ssh/blue-zone_ed25519

Host lmstudio-node
  HostName 203.0.113.52
  User root
  IdentityFile ~/.blue-zone/ssh/blue-zone_ed25519

Host router-node
  HostName 203.0.113.1
  User root
```

`BACKUPS_DIR` can override the backup output directory.

Every completed backup contains `manifest.json` with the epoch, guest type,
provider, and source paths. See [docs/restore.md](docs/restore.md) before
relying on a backup.

## Commands

Start with dry runs:

```bash
./scripts/bin/blue-zone.sh proxmox setup pve-node --dry-run
./scripts/bin/blue-zone.sh guest 100 --dry-run
./scripts/bin/blue-zone.sh guest 101 --dry-run
./scripts/bin/blue-zone.sh guest 102 --dry-run
./scripts/bin/blue-zone.sh guest 200 --dry-run
./scripts/bin/blue-zone.sh install 100 --forgejo --frigate --dry-run
./scripts/bin/blue-zone.sh backup 100 --dry-run
./scripts/bin/blue-zone.sh backup 200 --dry-run
```

Run changes:

```bash
./scripts/bin/blue-zone.sh proxmox setup pve-node
./scripts/bin/blue-zone.sh guest 100
./scripts/bin/blue-zone.sh install 100 --forgejo --frigate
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
a second VMID. For OPNsense, `--force` also requires a fresh
`opnsense/config.xml.age` before replacement.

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

The Docker Compose examples are Forgejo and Frigate with two generic cameras.
Tailscale and LM Studio are LXC guest profiles provisioned by `guest`, not Compose
install targets. Frigate uses the official standard
`ghcr.io/blakeblackshear/frigate:stable` image and the basic Docker Compose
layout from its installation guide.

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

### Tailscale exit node and LAN routes

Keep Tailscale off OPNsense. LAN routing belongs on the dedicated unprivileged
LXC profile. The CT root is disposable. Node identity lives on the host bind
mount at `/var/lib/blue-zone/guests/<vmid>/tailscale`, mounted to
`/var/lib/tailscale` inside the CT.

Set `type` to `lxc` and `profile` to `tailscale` in `guest.json`, put
`TS_AUTHKEY` and route args in `guests/<vmid>/tailscale/secrets.env`, then:

```bash
vmid=101
./scripts/bin/blue-zone.sh guest "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest "${vmid}"
```

Example `TS_EXTRA_ARGS`:

```bash
TS_EXTRA_ARGS="--advertise-exit-node --advertise-routes=203.0.113.0/24"
```

Replace `203.0.113.0/24` with the real LAN CIDR. Approve the exit node and
subnet routes in the Tailscale admin console. Set grants or ACLs so only
intended clients can use them. On Linux clients that should use the remote
LAN, enable route acceptance. The separate client option
`exit-node-allow-lan-access` keeps that client's own LAN reachable while using
the exit node. The advertised route exposes the remote LAN; the client option
preserves the client's local LAN.

Provision installs the native Tailscale package, enables forwarding inside the
CT network namespace, passes only `/dev/net/tun`, and runs `tailscale up` with
operator secrets. `--force` destroys only the managed CT root and keeps the
bind mount.

### LM Studio with shared NVIDIA GPU

Install the NVIDIA driver on the Proxmox host first so `/dev/nvidia*` and
`nvidia-smi` work. blue-zone does not install host drivers and does not use
VFIO passthrough for this profile.

Set `type` to `lxc` and `profile` to `lmstudio` in `guest.json`. Provision
creates an unprivileged CT, binds host state from
`/var/lib/blue-zone/guests/<vmid>/lmstudio` to `/root/.lmstudio`, passes only
discovered `/dev/nvidia*` nodes, installs matching NVIDIA userspace inside the
CT, then installs headless LM Studio llmster under systemd with the llama.cpp
runtime. The API listens on `0.0.0.0:1234` inside the CT so the guest LAN IP
is reachable.

```bash
vmid=102
./scripts/bin/blue-zone.sh guest "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest "${vmid}"
```

Allowlisted clients reach the CT over the LAN only. Do not publish Funnel or
any public HTTPS front. Gate TCP `1234` on the firewall so only approved LAN
hosts can dial the CT IP. Headless llmster has no server-side API auth from
the CLI yet; the firewall allowlist is the real gate.

```bash
# On the CT: download and load a tool-capable model that fits GPU VRAM
ssh lmstudio-node
export PATH="/root/.lmstudio/bin:$PATH"
lms get --gguf 'qwen/qwen2.5-coder-14b'
lms load
lms ps
logout

# From an allowlisted LAN client
ct_ip=203.0.113.52
curl -fsS "http://${ct_ip}:1234/v1/models"
```

Hermes Agent is the primary coding client. It runs on the laptop or desktop so
tools edit local workspaces. Point it at the CT over LAN:

```bash
hermes model
# provider: lmstudio
# base_url: http://203.0.113.52:1234/v1
# model: id from /v1/models
```

Other OpenAI-compatible agents such as Cline, Continue, Aider, or OpenCode
work the same way. Cursor native Plan, Ask, and Agent stay on Cursor cloud
models and are not this endpoint.

Pick a GGUF that fits host GPU memory. Large Moonshot Kimi K2-class GGUFs do
not fit a 16 GiB consumer GPU. Model blobs stay on the host bind mount and are
omitted from default backups. `--force` rebuilds the disposable root and leaves
model state in place. Use `--force` after the API bind change so the systemd
unit rewrites on an existing CT.

### OPNsense rebuildable router

OPNsense has no reliable stock unattended installer. Bake a managed golden
template once from a checksum-pinned official ISO, install and enable
`os-qemu-guest-agent`, mark the VM as a template named
`blue-zone-opnsense-cloud` with the `blue-zone` tag, then point `guest.json`
`template` at that VMID.

Example defaults: 4 GiB RAM, 2 cores, early `startup` order, two VirtIO NICs
with `net0` as LAN and `net1` as WAN. Bridge names stay private. IPs, DHCP,
DNS, firewall, and plugin state come only from encrypted `config.xml`.

```bash
vmid=200
# Place age-encrypted config at guests/200/opnsense/config.xml.age
./scripts/bin/blue-zone.sh guest "${vmid}" --dry-run
./scripts/bin/blue-zone.sh backup "${vmid}" --dry-run
```

Restore decrypts with `AGE_IDENTITY`, streams XML over SSH, installs
`/conf/config.xml` through the guest agent, then reboots. If guest-exec fails,
use the console importer with the attached ISO as the manual fallback.

`--force` for OPNsense is controlled downtime. It verifies
`opnsense/config.xml.age` exists under the guest tree, destroys only the exact
managed VMID, clones the template, restores config, then stops on any failed
gate. Test restore on isolated bridges before production cutover.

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

Make targets route to the CLI for Docker Compose on Debian service guests:

```bash
make deploy VMID=100 SERVICE=frigate
make create VMID=100
make logs VMID=100 SERVICE=frigate
make stop VMID=100
make start VMID=100
make restart VMID=100 SERVICE=frigate
make destroy VMID=100
```

`make start`, `make stop`, and `make restart` only act on Compose containers
inside the guest. They do not start or stop the Proxmox VM or LXC. Tailscale
and LM Studio guests have no Compose services, so those Make targets do not
apply to them.

To stop, start, or reboot a managed LXC on the Proxmox node, use `pct` over
SSH to `pve_host` from `guest.json`. Example for the LM Studio sample VMID:

```bash
pve_host="$(jq -r '.pve_host' "${HOME}/.blue-zone/guests/102/guest.json")"
vmid=102
ssh "${pve_host}" pct stop "${vmid}"
ssh "${pve_host}" pct start "${vmid}"
ssh "${pve_host}" pct reboot "${vmid}"
```

Managed guests also use `onboot=1`, so they start with the Proxmox host.
Use `./scripts/bin/blue-zone.sh guest <vmid> --destroy` or `--force` when you
need a guarded destroy or full rebuild, not day-to-day power control.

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
