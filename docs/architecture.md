# Architecture

## Boundaries

```mermaid
flowchart TD
  workstation -->|SSH using operator config| proxmox[Proxmox node]
  proxmox -->|qm clone, set, start, stop, destroy| guest[managed Debian guest]
  guest -->|remote sudo for files, Docker, and rsync| data["service data below /opt/blue-zone"]

  state[workstation state] --> backups[XDG backup directory]
```

Private VM config lives in the XDG config directory. Managed guest SSH keys
live under `~/.ssh/blue-zone/`. Backup output lives in the XDG state directory.
The checkout contains examples only.

## Local modules

`scripts/bin/blue-zone.sh` resolves `REPO_ROOT` from its own location and
dispatches commands.

`scripts/lib/config.sh` owns XDG paths and JSON loading.

`scripts/lib/transport.sh` owns SSH and rsync argument construction.

`scripts/lib/validate.sh` validates untrusted CLI and JSON values.

`scripts/lib/services.sh` defines the service contract shared by install and
Compose commands.

`scripts/lib/common.sh` remains a compatibility source for those libraries and
small CLI helpers.

`config/default-values.sh` holds every hardcoded operational default as a
plain `DEFAULT_*` literal, never self-referential. A script that needs one
applies the "if not set, use the default" formula itself at the point of
use, for example `CORES="${CORES:-${DEFAULT_CORES}}"`, so a value set
earlier by the environment or by another script always wins. Local scripts
source it directly. Scripts shipped alone to a remote host
(`scripts/vm/debian/provision.sh`, `scripts/remote/docker.sh`) have its
content bundled ahead of them before encoding, since a remote host has no
checkout to source from.

## VM lifecycle

Provisioning sends one encoded provision script to the configured Proxmox SSH
alias. The node-side script completes read-only preflight first:

1. Validate all input.
2. Query guest and template configuration.
3. Require exact names, template state, and the `blue-zone` tag.
4. Validate the optional disk and compare resolved identity exactly.
5. Compare cloud-init user, SSH key, agent, sizing, network, and vendor data.
6. Validate cached image provenance.

Only then may it download an image, create a marked template, clone a marked
guest, write a snippet, attach a disk, and start the guest.

Resources created during a failed run are tracked for cleanup. A data disk is
detached before cleanup destroys a newly created guest. The provisioner never
formats that disk.

Destroy queries config separately from absence handling. It refuses query
errors, templates, unmarked guests, and name mismatches.

## Install and services

Install validates every local asset and remote privilege access before copying
service files. Files use guest-side `mktemp`, `tee`, and atomic rename.

The Compose CLI uses the same guest transport and runs each staged service
with that service's project directory so a guest `.env` beside the compose
file is loaded. Make targets call this CLI and do not parse private config
themselves.

## Backups

Backup validates all configured and selected paths before creating state. It
uses a mode-0700 staging directory below the backup root. Remote and local
sources are contained in separate trees. A successful atomic rename publishes
the run with `manifest.json`.

## Release gates

`make check` runs formatting, ShellCheck, and Bats.
