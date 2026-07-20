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

The default config directory is:

```text
${XDG_CONFIG_HOME:-$HOME/.config}/blue-zone
```

Set `BLUE_ZONE_CONFIG_HOME` to replace it. VM files use the name
`vm.<vmid>.json`. The backup path list is `backup.json`.

Create config from the public examples:

```bash
config_home="${BLUE_ZONE_CONFIG_HOME:-${XDG_CONFIG_HOME:-${HOME}/.config}/blue-zone}"
mkdir -p "${config_home}"
cp config/vm.json.example "${config_home}/vm.100.json"
cp config/backup.json.example "${config_home}/backup.json"
chmod 0600 "${config_home}/vm.100.json" "${config_home}/backup.json"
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
  IdentityFile ~/.ssh/blue-zone/blue-zone_ed25519
```

If you still have an old `config/targets/vm.<vmid>.json` copy, move it to the
XDG config directory and delete the checkout copy before publishing.

The generated guest key defaults to:

```text
~/.ssh/blue-zone/blue-zone_ed25519
```

`SSH_KEYS_DIR` can override that directory for tests and controlled automation.

## State and backups

The default state directory is:

```text
${XDG_STATE_HOME:-$HOME/.local/state}/blue-zone
```

Set `BLUE_ZONE_STATE_HOME` to replace it. Backups are written under
`<state home>/backups/<epoch>/`. Every completed backup contains
`manifest.json` with the epoch and source paths.

See [docs/restore.md](docs/restore.md) before relying on a backup.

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
./scripts/bin/blue-zone.sh compose 100 up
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

Guests and templates created by older revisions may lack the managed tag. This
tool will not adopt them. Audit and migrate such resources manually before use.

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

The examples include Forgejo, two generic Frigate cameras, and Tailscale.
Container images are pinned to Linux amd64 manifest digests.

Workstation environment variables do not reach Compose over SSH. Each service
Compose run uses that service's staging directory as the project directory, so
a guest `.env` next to that service's compose file is loaded for that service.

Frigate camera URLs are secrets. Put them on the guest at
`/opt/blue-zone/data/frigate/.env`:

```bash
FRIGATE_CAMERA_1_URL=rtsp://camera-1.example.test/stream
FRIGATE_CAMERA_2_URL=rtsp://camera-2.example.test/stream
```

Tailscale uses browser login, not a pre-auth key. Start the service, read the
login URL from logs, open it, and approve the node:

```bash
./scripts/bin/blue-zone.sh compose 100 up tailscale
./scripts/bin/blue-zone.sh compose 100 logs tailscale
```

State under `/opt/blue-zone/data/tailscale` keeps the node signed in across
restarts. The example uses host networking and adds `NET_ADMIN` plus
`NET_RAW` so the container can manage the tunnel device.

Install stages each selected service under `/opt/blue-zone/data/<name>/` on
the guest, with `docker-compose.yaml` next to that service's data and config.
The home symlink `~/blue-zone` points at that same tree. The `compose`
command starts or stops every installed service, or starts, stops, or tails
one named service, through the same SSH transport as other guest work.
`compose logs` needs a service name.

Make targets route to the CLI:

```bash
make up VMID=100
make logs VMID=100 SERVICE=frigate
make down VMID=100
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
