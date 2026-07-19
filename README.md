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

The Proxmox SSH alias must connect as an account allowed to run `qm`. Guest
work uses the configured guest account with passwordless remote `sudo -n`.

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
cp config/vm.json.example "${config_home}/vm.201.json"
cp config/backup.json.example "${config_home}/backup.json"
chmod 0600 "${config_home}/vm.201.json" "${config_home}/backup.json"
```

Edit those copies. Use SSH aliases or documentation addresses such as
`203.0.113.10`. Do not put operator config in the checkout.

If you still have an old `config/targets/vm.<vmid>.json` copy, move it to the
XDG config directory and delete the checkout copy before publishing.

The generated guest key defaults to:

```text
<config home>/ssh/blue-zone_ed25519
```

`SSH_KEYS_DIR` can override that location for tests and controlled automation.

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
./scripts/bin/blue-zone.sh vm 201 --dry-run
./scripts/bin/blue-zone.sh install 201 --forgejo --frigate --dry-run
./scripts/bin/blue-zone.sh backup 201 --dry-run
```

Run changes:

```bash
./scripts/bin/blue-zone.sh vm 201
./scripts/bin/blue-zone.sh install 201 --forgejo --frigate
./scripts/bin/blue-zone.sh compose 201 up
./scripts/bin/blue-zone.sh compose 201 logs frigate
./scripts/bin/blue-zone.sh backup 201
```

Destroy only the configured guest:

```bash
./scripts/bin/blue-zone.sh vm 201 --destroy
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

The examples include Forgejo and two generic Frigate cameras. Container images
are pinned to Linux amd64 manifest digests.

Set the camera URLs outside the checkout:

```bash
export FRIGATE_CAMERA_1_URL='rtsp://camera-1.example.test/stream'
export FRIGATE_CAMERA_2_URL='rtsp://camera-2.example.test/stream'
```

Install stages each selected service's own Compose file under
`/opt/blue-zone/service/<name>/docker-compose.yaml` on the guest. The
`compose` command starts, stops, or tails one service, or every installed
service at once, through the same SSH transport as other guest work.

Make targets route to the CLI:

```bash
make up VMID=201
make logs VMID=201 SERVICE=frigate
make down VMID=201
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
