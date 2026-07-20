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

Edit those copies. Set `pve_host` and `name` to OpenSSH `Host` aliases that
define `HostName`, `User`, and `IdentityFile` in `~/.ssh/config`. Guest
`ip` and `gateway` may still use documentation addresses such as
`203.0.113.10`. Do not put operator config in the checkout.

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
Frigate defaults to CPU detect and software decode, sized for a couple of
low-resolution cameras on an entry-level CPU. See the comments at the top of
`config.yaml` and `docker-compose.yaml` for the switch to an NVIDIA GPU
detector and decode once camera count or resolution outgrows CPU.

Workstation environment variables do not reach Compose over SSH. Each service
Compose run uses that service's staging directory as the project directory, so
a guest `.env` next to that service's compose file is loaded for that service.

Frigate camera URLs are secrets. Install pushes every file below
`~/blue-zone/vm/<vmid>/<service>/` onto the guest at the matching path below
`/opt/blue-zone/data/<service>/`, so a filled `.env` there reaches the guest
automatically on the next install. No local override directory means nothing
extra is pushed for that service. Start from the tracked example:

```bash
vmid=100
mkdir -p "${HOME}/blue-zone/vm/${vmid}/frigate"
cp config/service/frigate/.env.example \
  "${HOME}/blue-zone/vm/${vmid}/frigate/.env"
chmod 600 "${HOME}/blue-zone/vm/${vmid}/frigate/.env"
# fill the generic camera URLs with private operator values
```

```bash
FRIGATE_CAMERA_1_URL=rtsp://user:password@camera-1.example.test
FRIGATE_CAMERA_2_URL=rtsp://user:password@camera-2.example.test
```

Each var is the base URL only: host, port, credentials. `config.yaml` appends
the main and sub stream path segments, since those are the only part that
differs between a camera's two RTSP profiles. The tracked example uses
Reolink's `h264Preview_01_main` / `h264Preview_01_sub`; edit both segments in
`config.yaml` if your camera uses different names.

```bash
./scripts/bin/blue-zone.sh install 100 --frigate --force
```

Install always overwrites a destination file that already exists, such as a
`.env` staged by an earlier install. Without `--force` it asks first, prompt
on stderr, `y` or `yes` on stdin to proceed. `--force` skips that prompt.

Switching to the GPU path needs NVIDIA drivers plus nvidia-container-toolkit
on the guest, and Proxmox GPU passthrough with KVM enabled for that VM.

Frigate prints a random admin password to the container log on first boot,
once. Use `make stop` to pause it and `make start` to resume that same
container rather than creating a new one, so that first log, along with the
rest of `make logs` history, survives a stop/start cycle. `make destroy`
removes the container instead, so a later `make create` builds a fresh one
and prints a new password, only reach for `destroy` when you actually want
that. Log in as `admin` with the password from the first ever start, then set
your own password under Settings > Users.

Tailscale uses browser login, not a pre-auth key. Start the service, read the
login URL from logs, open it, and approve the node:

```bash
./scripts/bin/blue-zone.sh compose 100 create tailscale
./scripts/bin/blue-zone.sh compose 100 logs tailscale
```

State under `/opt/blue-zone/data/tailscale` keeps the node signed in across
restarts. The example uses host networking and adds `NET_ADMIN` plus
`NET_RAW` so the container can manage the tunnel device.

Install stages each selected service under `/opt/blue-zone/data/<name>/` on
the guest, with `docker-compose.yaml` next to that service's data and config.
On the guest, `~/blue-zone` symlinks to `/opt/blue-zone/data`, a shortcut into
that same tree for anyone who logs in directly. The `compose` command
creates, destroys, starts, stops, or tails one named service, or every
installed service, through the same SSH transport as other guest work.
`create` builds the container if missing then starts it; `destroy` removes
it; `start` and `stop` act on an existing container without creating or
removing it. `compose logs` needs a service name.

Make targets route to the CLI:

```bash
make create VMID=100
make logs VMID=100 SERVICE=frigate
make stop VMID=100
make start VMID=100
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
