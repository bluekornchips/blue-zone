# blue-zone

blue-zone is a Bash CLI for a small Proxmox environment. It provisions a
managed Debian guest, installs Docker service files, and creates local backups.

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

- Proxmox `qm`
- wget
- libguestfs-tools
- jq

Guest baseline is Debian 12 bookworm amd64 with Docker Compose on the guest.

`pve_host` and `name` must be OpenSSH `Host` aliases, never IP addresses.
Each alias must set `HostName` in SSH config. The Proxmox alias must connect as
an account allowed to run `qm`. Guest work uses the configured guest account
with passwordless remote `sudo -n`.

## Private configuration

The default workstation tree is:

```text
~/blue-zone/
  ssh/blue-zone_ed25519
  ssh/blue-zone_ed25519.pub
  backups/<epoch>/
  vm/<vmid>/config.json
  vm/<vmid>/backup.json
```

Set `BLUE_ZONE_HOME` to replace `~/blue-zone`. Shared managed guest keys live
under `<home>/ssh/`. Put a key under `vm/<vmid>/ssh/` only when that key is for
one guest, then point OpenSSH `IdentityFile` there. Each guest keeps
`config.json` and `backup.json` in its own directory. Backup runs land under
`<home>/backups/<epoch>/`.

Create config from the public examples:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/blue-zone}"
mkdir -p "${home}/ssh" "${home}/vm/100"
cp config/vm.json.example "${home}/vm/100/config.json"
cp config/backup.json.example "${home}/vm/100/backup.json"
chmod 0600 "${home}/vm/100/config.json" "${home}/vm/100/backup.json"
```

For a Tailscale exit-node guest, start from the lean example instead:

```bash
mkdir -p "${home}/vm/101"
cp config/vm.exit.json.example "${home}/vm/101/config.json"
chmod 0600 "${home}/vm/101/config.json"
```

Edit those copies. Set `pve_host` and `name` to OpenSSH `Host` aliases that
define `HostName`, `User`, and `IdentityFile` in `~/.ssh/config`. Guest
`ip` and `gateway` may still use documentation addresses such as
`203.0.113.10`. Do not put operator config in the checkout.

Managed guests start at boot (`onboot=1`). Template 9000 is baked lean: 1 GiB
RAM, 1 core, and the cloud image grown by 8 GiB. An existing larger template
is not resized; destroy and recreate that template if you want the new size.

Example SSH config:

```text
Host pve-node
  HostName 203.0.113.10
  User root
  IdentityFile ~/.ssh/your-pve-key

Host guest-node
  HostName 203.0.113.50
  User blue-zone
  IdentityFile ~/blue-zone/ssh/blue-zone_ed25519
```

The generated shared guest key defaults to:

```text
~/blue-zone/ssh/blue-zone_ed25519
```

`SSH_KEYS_DIR` can override that directory for tests and controlled automation.
`BACKUPS_DIR` can override the backup output directory.

Every completed backup contains `manifest.json` with the epoch and source
paths. See [docs/restore.md](docs/restore.md) before relying on a backup.

## Commands

Start with dry runs:

```bash
./scripts/bin/blue-zone.sh vm 100 --dry-run
./scripts/bin/blue-zone.sh install 100 --forgejo --frigate --tailscale --dry-run
./scripts/bin/blue-zone.sh backup 100 --dry-run
```

Run changes:

```bash
./scripts/bin/blue-zone.sh vm 100
./scripts/bin/blue-zone.sh install 100 --forgejo --frigate --tailscale
./scripts/bin/blue-zone.sh compose 100 create
./scripts/bin/blue-zone.sh compose 100 logs frigate
./scripts/bin/blue-zone.sh backup 100
```

Destroy only the configured guest:

```bash
./scripts/bin/blue-zone.sh vm 100 --destroy
```

Destroy checks the exact configured name, the `blue-zone` tag, and template
status on the node. A missing guest is success. Query errors, unmanaged guests,
name mismatches, and templates fail closed.

Guests and templates without the managed tag are never adopted. Audit and
handle such resources by hand before use.

`--force` runs the same guarded destroy before provisioning. It cannot target
a second VMID.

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
a guest `.env` next to that service's compose file is loaded for that service.

Install pushes every file below `~/blue-zone/vm/<vmid>/<service>/` onto the
guest at the matching path below `/opt/blue-zone/data/<service>/`. No local
override directory means nothing extra is pushed for that service.

Frigate camera URLs are secrets. Copy the tracked example, fill full quality
and low resolution RTSP URLs for each camera, then install:

```bash
vmid=100
mkdir -p "${HOME}/blue-zone/vm/${vmid}/frigate"
cp config/service/frigate/.env.example \
  "${HOME}/blue-zone/vm/${vmid}/frigate/.env"
chmod 600 "${HOME}/blue-zone/vm/${vmid}/frigate/.env"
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

When Tailscale runs on the Proxmox host, Serve can publish Frigate without
installing Tailscale in the guest. Frigate port `8971` uses a self-signed
certificate, so use Tailscale's `https+insecure` backend scheme:

```bash
vmid=100
config="${HOME}/blue-zone/vm/${vmid}/config.json"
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

Tailscale uses browser login, not a pre-auth key. For an exit node, use the
lean VM example, install only Tailscale, start it, log in from the container
logs, then approve the exit node in the Tailscale admin console:

```bash
vmid=101
home="${BLUE_ZONE_HOME:-${HOME}/blue-zone}"
mkdir -p "${home}/vm/${vmid}/tailscale"
cp config/vm.exit.json.example "${home}/vm/${vmid}/config.json"
cp config/service/tailscale/.env.example \
  "${home}/vm/${vmid}/tailscale/.env"
# fill pve_host, name, guest_user, ip, and gateway
./scripts/bin/blue-zone.sh vm "${vmid}"
./scripts/bin/blue-zone.sh install "${vmid}" --tailscale --force
./scripts/bin/blue-zone.sh compose "${vmid}" create tailscale
./scripts/bin/blue-zone.sh compose "${vmid}" logs tailscale
```

Install stages IP forwarding under `/etc/sysctl.d/99-blue-zone-tailscale.conf`
and applies it. Compose uses host networking, `TS_USERSPACE=false`, and
`TS_EXTRA_ARGS` from the guest `.env`. State under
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
