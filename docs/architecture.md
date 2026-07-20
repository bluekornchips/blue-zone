# Architecture

## Boundaries

```mermaid
flowchart TD
  workstation -->|SSH using operator config| proxmox[Proxmox node]
  proxmox -->|qm clone, set, start, stop, destroy| guest[managed Debian guest]
  guest -->|remote sudo for files, Docker, and rsync| data["service data below /opt/blue-zone"]

  state["~/.blue-zone"] --> guestsTree["guests/"]
  state --> proxmoxTree["proxmox/"]
  state --> backups["backups/"]
```

Private guest config lives under `~/.blue-zone/guests/<vmid>/`. Proxmox node
Tailscale and notification config lives under `~/.blue-zone/proxmox/`. Shared
managed guest SSH keys live under `~/.blue-zone/ssh/`. A key that belongs to
one guest may live under that guest directory instead. Backup output lives
under `~/.blue-zone/backups/`. The checkout contains `config/example/` only.

## Local modules

`scripts/bin/blue-zone.sh` resolves `REPO_ROOT` from its own location and
dispatches commands.

`scripts/lib/config.sh` owns workstation paths and JSON loading for
`guests/` and `proxmox/`.

`scripts/lib/transport.sh` owns SSH and rsync argument construction.

`scripts/lib/validate.sh` validates untrusted CLI and JSON values.

`scripts/lib/services.sh` defines the service contract shared by install and
Compose commands.

`scripts/lib/common.sh` sources those libraries and defines small shared CLI
helpers.

`scripts/guest.sh` and `scripts/guests/` own guest lifecycle. They pair with
`~/.blue-zone/guests/`.

`scripts/proxmox.sh` orchestrates node setup. Modules under
`scripts/lib/proxmox/` and remotes `scripts/remote/proxmox-*.sh` own harden,
Tailscale, and SMTP notifications. They pair with `~/.blue-zone/proxmox/`.

`config/default-values.sh` holds every hardcoded operational default as a
plain `DEFAULT_*` literal, never self-referential. A script that needs one
applies the "if not set, use the default" formula itself at the point of
use, for example `CORES="${CORES:-${DEFAULT_CORES}}"`, so a value set
earlier by the environment or by another script always wins. Local scripts
source it directly. Scripts shipped alone to a remote host, such as
`scripts/guests/debian/provision.sh` and `scripts/remote/docker.sh`, have its
content bundled ahead of them before encoding, since a remote host has no
checkout to source from.

## Guest lifecycle

Provisioning sends one encoded provision script to the configured Proxmox SSH
alias. The node-side script completes read-only preflight first:

1. Validate all input.
2. Query guest and template configuration.
3. Require exact names, template state, and the `blue-zone` tag.
4. Validate the optional disk and compare resolved identity exactly.
5. Compare cloud-init user, SSH key, agent, sizing, network, and vendor data.
6. Validate cached image provenance.

Only then may it download an image, create a marked template, clone a marked
guest, write a snippet, attach a disk, enable start-at-boot, and start the
guest. New templates grow the cloud image by `DEFAULT_DISK_GB` and use lean
template memory and core defaults from `config/default-values.sh`.

Cloud-init vendor data locks root, disables root SSH password login, and
grants the guest service account passwordless sudo. Guest access is SSH key
only.

Resources created during a failed run are tracked for cleanup. A data disk is
detached before cleanup destroys a newly created guest. The provisioner never
formats that disk.

Once the node-side script starts the guest, the workstation polls guest SSH,
then blocks on `cloud-init status --wait`. SSH comes up before cloud-init
finishes installing its own packages, such as `qemu-guest-agent`, so a caller
that runs its own apt-get right after SSH succeeds, such as install's Docker
setup, would otherwise race that install for the dpkg lock.

Destroy queries config separately from absence handling. It refuses query
errors, templates, unmarked guests, and name mismatches.

## Proxmox node setup

`proxmox setup` hardens the node, installs Tailscale from `TS_AUTHKEY` in
`proxmox/secrets.env`, then applies SMTP notification endpoints and matchers
from `proxmox/notifications.json` plus SMTP secrets through `pvesh`.

Harden covers time sync, SMART, SSH key-only, sysctl, daily `/etc/pve`
backups, KVM checks, and host guest-agent when the node is virtualized.

## Install and services

Install validates every local asset and remote privilege access before copying
service files. Files use guest-side `mktemp`, `tee`, and atomic rename.

After staging a service's tracked `docker-compose.yaml` and config, install
also walks `~/.blue-zone/guests/<vmid>/<service>/` and pushes every file found
there to the matching path below `/opt/blue-zone/data/<service>/`. This is
how an operator `secrets.env` or other local secret reaches the guest, without
ever entering the checkout. A missing local directory is not an error.

The Compose CLI uses the same guest transport and runs each staged service
with that service's project directory so a guest `secrets.env` beside the
compose file is loaded. Make targets call this CLI and do not parse private
config themselves.

## Backups

Backup validates all configured and selected paths before creating state. It
uses a mode-0700 staging directory below the backup root. Remote and local
sources are contained in separate trees. A successful atomic rename publishes
the run with `manifest.json`. Paths come from
`guests/<vmid>/backup-paths.json`.

## Release gates

`make check` runs formatting, ShellCheck, and Bats.
