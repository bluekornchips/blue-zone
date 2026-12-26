# Architecture

## Boundaries

```mermaid
flowchart TD
  workstation -->|SSH using operator config| proxmox[Proxmox node]
  proxmox -->|qm clone, set, start, stop, destroy| guest[managed Debian or OPNsense VM]
  proxmox -->|pct create, set, start, stop, destroy| lxc[managed LXC profile]
  guest -->|root SSH with shared lab key for files, Docker, and rsync| data["service data below /opt/blue-zone"]
  guest -->|guest agent config restore| opnsense[OPNsense router]
  lxc -->|host bind mount| stateBind["/var/lib/blue-zone/guests/vmid/profile"]

  state["~/.config/blue-zone"] --> sshTree["ssh shared"]
  state --> keysTree["keys shared"]
  state --> hostsTree["hosts/pve_alias/"]
  hostsTree --> guestsTree["guests/vmid/"]
  hostsTree --> proxmoxTree["proxmox/"]
  hostsTree --> backups["backups/"]
```

Private guest config lives under
`~/.config/blue-zone/hosts/<pve_alias>/guests/<vmid>/`. Proxmox node Tailscale and
notification config lives under `~/.config/blue-zone/hosts/<pve_alias>/proxmox/`.
Backup output lives under `~/.config/blue-zone/hosts/<pve_alias>/backups/`. Shared
lab SSH and age keys stay at the blue-zone root. Operator example trees live under
`examples/` in the checkout.

Tracked examples under `examples/guests/` are named by profile. Sample
VMIDs and copy steps live in [docs/guests.md](guests.md).

## Local modules

`scripts/bin/blue-zone.sh` resolves `REPO_ROOT` from its own location and
dispatches commands.

`scripts/lib/config.sh` owns workstation paths and JSON loading for
`hosts/<alias>/guests/` and `hosts/<alias>/proxmox/`.

`scripts/lib/transport.sh` owns SSH and rsync argument construction.

`scripts/lib/validate.sh` validates untrusted CLI and JSON values.

`scripts/lib/services.sh` defines the Docker service contract shared by
install and Compose commands for Forgejo and Frigate.

`scripts/lib/common.sh` sources those libraries and defines small shared CLI
helpers.

`scripts/guest.sh` owns shared guest orchestration. Type hooks live in
`scripts/guests/{debian,lxc,opnsense}.sh`. Remote provisioners live under
`scripts/guests/<type>/`. Config pairs with
`~/.config/blue-zone/hosts/<alias>/guests/`.

`scripts/proxmox.sh` orchestrates node setup. Modules under
`scripts/lib/proxmox/` and remotes `scripts/remote/proxmox-*.sh` own harden,
Tailscale, and SMTP notifications. They pair with
`~/.config/blue-zone/hosts/<alias>/proxmox/`.

`config/defaults.sh` sources every module under `config/guests/`. Every
hardcoded operational default is a plain `DEFAULT_*` literal, never
self-referential. The aggregator keeps the module paths in
`DEFAULT_VALUES_FILES`. A script that needs one default applies the "if not
set, use the default" formula itself at the point of use, for example
`CORES="${CORES:-${DEFAULT_CORES}}"`, so a value set earlier by the
environment or by another script always wins. Local scripts source the
aggregator. Scripts shipped alone to a remote host, such as
`scripts/guests/debian/provision.sh`, `scripts/guests/lxc/provision.sh`,
OPNsense provision modules, and `scripts/remote/docker.sh`, concatenate
`"${DEFAULT_VALUES_FILES[@]}"` ahead of them before encoding, since a remote
host has no checkout to source from.

## Guest lifecycle

### Debian

Provisioning sends one encoded provision script to the configured Proxmox SSH
alias. The node-side script runs its preflight gates before any guest, template,
or image change. The one exception is removing a stale vendor snippet for an
absent VMID. The gates are:

1. Validate all input.
2. Query guest and template configuration.
3. Require exact names, template state, and the `blue-zone` tag.
4. Validate the optional disk and compare resolved identity exactly.
5. Compare cloud-init user, agent, sizing, network, and vendor data.
6. Validate cached image provenance.

Only then may it download an image, create a marked template, clone a marked
guest, write a snippet, attach an optional data disk, enable start-at-boot, and
start the guest. New templates grow the template disk by `DEFAULT_DISK_GB` and
use lean template memory and core defaults from `config/defaults.sh`.

Cloud-init vendor data enables key-only root SSH with the managed public key
and installs qemu-guest-agent. Workstation guest SSH uses root with the managed
private key and BatchMode.

Resources created during a failed run are tracked for cleanup. A data disk is
detached before cleanup destroys a newly created guest. The provisioner never
formats that disk.

Once the node-side script starts the guest, the workstation polls guest SSH,
then blocks on `cloud-init status --wait`. SSH comes up before cloud-init
finishes installing its own packages, such as `qemu-guest-agent`, so a caller
that runs its own apt-get right after SSH succeeds, such as install's Docker
setup, would otherwise race that install for the dpkg lock.

### LXC profiles

LXC profiles share one unprivileged provisioner under `scripts/guests/lxc/`.
A profile needs `scripts/guests/lxc/<profile>.sh`, a
`<profile>_resource_defaults` hook, and a name that is not a reserved
provision basename. That module owns resource defaults, optional config
parse, mount target, preflight, device attach, bootstrap, and health hooks.
Provision bundles the selected profile module plus the shared provision
scripts. Mullvad also bundles the Tailscale module because it composes that
profile.

The CT root on configured guest storage, examples use `local-lvm`, is disposable.
Durable state lives only on a host bind mount under
`/var/lib/blue-zone/guests/<vmid>/<profile>`. Current modules:

- LM Studio mounts to `/root/.lmstudio`
- Tailscale and Mullvad mount to `/var/lib/tailscale`
- Syncthing mounts to `/var/lib/syncthing`
- Webhost mounts to `/var/lib/webhost`, stores the mode `0600` Cloudflare Tunnel
  token under `cloudflared/token.env`, and keeps Compose files and durable app
  volumes under `app` and `data`

Preflight validates profile, bridge, ostemplate, rootfs size, static network,
state path prefix, and required host devices. LM Studio requires an active host
NVIDIA driver and discovered `/dev/nvidia*` nodes. The API binds the guest static IPv4 at port 1234
so allowlisted LAN clients can reach the CT; operators must firewall that port
because headless llmster has no server-side API auth yet. Tailscale
requires `/dev/net/tun` and a real `TS_AUTHKEY`. Syncthing requires a real
`SYNCTHING_GUI_PASSWORD` and enables the web GUI on `0.0.0.0:8384` with that
admin password; folders stay Syncthing defaults. Syncthing sync data fills the
host filesystem under `state_path`, so operators should mount a sized volume
there before large peers join. See [docs/guests/syncthing.md](guests/syncthing.md).
Provision refuses unmanaged CTs and configuration drift. `--force` destroys only
the managed CT root and never deletes the bind path. Destroy refuses privileged
CTs.

When a managed CT already exists and matches desired config, provision starts
it and reuses it. Profile bootstrap runs on every provision and skips the steps
recorded under `.bootstrap`, so a run that stopped midway resumes. Use `--force`
to rebuild the disposable root and re-bootstrap.
Create always installs one shared workstation public key into every Debian VM
and LXC guest. That single private key lives at
`~/.config/blue-zone/ssh/blue-zone_ed25519` and is reused across all
guests. It is an Ed25519 identity key. Provision mints it with
`ssh-keygen -t ed25519` when missing. Workstation, Proxmox node, and guest
OpenSSH must be 10.0 or newer so they negotiate `mlkem768x25519-sha256`.
Debian install uses cloud-init and `qm set --sshkeys`. When guest `config.json`
includes `ip`, blue-zone writes a `Host` block for `name` into the derived
config, `${BLUE_ZONE_HOME}/ssh/config`, with `IdentityFile` set to that shared
key. blue-zone rewrites that file before each SSH call and each guest rsync
call. A run that creates a guest clears its alias and HostName from
`known_hosts` before the post-provision SSH wait.

Other LXC profiles run native packages under systemd inside the CT with
`nesting=0`. The `webhost` profile is the scoped exception that enables
`keyctl=1,nesting=1` so Docker Compose runs inside an unprivileged CT beside
Tailscale Serve or Funnel.

To add a profile: create `scripts/guests/lxc/<name>.sh`,
`config/guests/<name>.sh`, examples and docs as needed, and tests.
No allowlist edit is required.

### OPNsense

OPNsense does not offer a reliable stock unattended installer. Operators bake a
managed golden template once from a checksum-pinned official ISO with
`os-qemu-guest-agent` installed and enabled. Provisioning never creates that
template and never silently adopts an unmanaged VM.

Preflight requires the golden template VMID, expected name
`blue-zone-opnsense-cloud`, `blue-zone` tag, template state, and guest agent.
Guest `config.json` supplies ordered NIC definitions. Default shape is two
VirtIO NICs, early startup order, 4 GiB RAM, and 2 cores. Bridge names remain
private. Full router state is restored only from age-encrypted `config.xml`.

After clone and start, the workstation decrypts config to a mode-0600 temporary
file, uploads it, and runs `scripts/remote/opnsense-restore.sh` on the node.
That script waits for the guest agent, streams `/conf/config.xml` through
`qm guest exec --pass-stdin`, validates the guest exitcode in the JSON
response, then reboots. On success it removes temporary plaintext. `--force`
requires an existing encrypted backup before destroying the managed VMID.

Destroy queries config separately from absence handling. It refuses query
errors, templates, unmarked guests, and name mismatches. LXC destroy also
refuses privileged containers.

## Proxmox node setup

`proxmox setup` hardens the node, installs Tailscale from `TS_AUTHKEY` in
`proxmox/secrets.env`, then applies SMTP notification endpoints and matchers
from `proxmox/notifications.json` plus SMTP secrets through `pvesh`.

Harden covers time sync, SMART, SSH key-only, sysctl, daily `/etc/pve`
backups, KVM checks, and host guest-agent when the node is virtualized.

## Node state

blue-zone keeps its durable node state under `/var/lib/blue-zone`:

- `/var/lib/blue-zone/guests/<vmid>/<profile>` is the bind path for each LXC
  profile. `state_path` must sit under `/var/lib/blue-zone/guests/<vmid>/`.
- `/var/lib/blue-zone/guests/<vmid>/<profile>/.bootstrap/<step>` records each
  completed LXC bootstrap step. Later runs skip a recorded step. Create removes
  `.bootstrap`, so a rebuilt CT bootstraps from scratch.
- `/var/lib/blue-zone/pve-config-backup` holds the daily `/etc/pve` archives
  from harden.

Files outside that tree live in Proxmox default storage: the cached Debian source
image and baked template image under `/var/lib/vz/template/iso`, cloud-init
snippets under `/var/lib/vz/snippets`.

## Install and services

Install validates every local asset and root SSH reachability with the managed
key before copying service files. Files use guest-side `mktemp`, `tee`, and
atomic rename.

After staging a service's tracked `docker-compose.yaml` and config, install
also walks `~/.config/blue-zone/hosts/<pve_alias>/guests/<vmid>/<service>/` and
pushes every file found there to the matching path below
`/opt/blue-zone/data/<service>/`. This is how an operator `secrets.env` or other
local secret reaches the guest, without ever entering the checkout. A missing
local directory is not an error.

Install covers Forgejo and Frigate only. LM Studio and Tailscale are native LXC
profiles provisioned by `guest`, not Docker install targets.

The Compose CLI uses the same guest transport and runs each staged service
with that service's project directory. Frigate loads a guest `secrets.env`
beside its compose file through its tracked `env_file` declaration; Forgejo
does not. Make targets call this CLI and read guest `type` from the
host-scoped `config.json` only to choose LXC versus Compose routing; the CLI
loads the rest of private config.

Tailscale stays on its dedicated LXC profile for exit-node and LAN subnet
routing. The separate Mullvad LXC profile composes Tailscale with an
operator-generated WireGuard config from an existing Mullvad account.
Routing follows that supplied WireGuard config; blue-zone does not install a
separate control-plane route. blue-zone does not use Tailscale's billed
Mullvad add-on. Tailscale is not installed into OPNsense by this tool. Host
Tailscale from `proxmox setup` is for host identity only, SSH and
notifications over the tailnet, not LAN routing or service Serve. See
[docs/guests/mullvad.md](guests/mullvad.md) for the Mullvad runbook.

## Backups

Backup validates all configured and selected paths before creating state. It
uses a mode-0700 staging directory below the backup root. A successful atomic
rename publishes the run with `manifest.json`. Paths come from
`hosts/<pve_alias>/guests/<vmid>/backup-paths.json`.

Providers:

- `paths` for Debian and LXC guests. Remote and local sources are contained in
  separate trees. LM Studio model blobs stay on the host bind mount and are
  omitted from default backups. Tailscale state under `/var/lib/tailscale` may
  be listed when the operator wants node identity covered. Syncthing home under
  `/var/lib/syncthing` is listed in the profile example backup paths.
- `opnsense` downloads `config.xml` through the read-only backup API, validates
  OPNsense XML, encrypts with age, records checksum metadata, copies the
  encrypted file into `hosts/<pve_alias>/guests/<vmid>/opnsense/` for rebuild.
  `meta.json` records a `retention` value, 20 by default, for operator policy;
  blue-zone never prunes older runs. `include_rrd` defaults to false. The
  download is not stripped; backup only warns when RRD tags appear.

## Release gates

Bare `make` and `make ci` run ShellCheck then Bats. `make e2e` adds
`blue-zone health` for configured running LXC and OPNsense guests. No guest
configs means the health step skips.
