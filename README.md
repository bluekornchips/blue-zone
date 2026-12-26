# blue-zone

blue-zone is a Bash CLI for a small Proxmox environment. It provisions managed
guests, installs Docker service files, hardens the Proxmox node, configures
Tailscale and built-in notifications, and creates local backups.

Supported guest profiles:

- Debian service guest, example VMID 100
- Unprivileged Tailscale LXC exit node and LAN subnet router, example VMID 101
- Unprivileged NVIDIA LM Studio LXC, example VMID 102
- Unprivileged Syncthing LXC sync hub, example VMID 103
- Unprivileged [bring-your-own Mullvad](docs/guests/mullvad.md) LXC exit node,
  example VMID 104
- Unprivileged [local web host](docs/guests/webhost.md) LXC with Cloudflare
  Tunnel, Zero Trust Access, and Docker Compose, example VMID 105
- Rebuildable OPNsense router from a golden template, example VMID 200

Operator walkthroughs for those profiles live in
[docs/guests.md](docs/guests.md). Operator identity, addresses, SSH keys, and
backup output stay outside the checkout.

## Requirements

Workstation:

- Bash 3.2 or newer
- jq
- OpenSSH 10.0 or newer, for `ed25519` identity keys with `mlkem768x25519-sha256` PQ KEX
- rsync
- find
- `sha256sum` or `shasum` for install and backup digests
- curl and age for OPNsense API backups
- Docker with the Compose plugin for validation
- Bats 1.5 or newer and ShellCheck for development

Proxmox node:

- Proxmox `qm`, `pct`, and `pvesh`
- OpenSSH 10.0 or newer, so the node enforces `mlkem768x25519-sha256` PQ KEX
- wget
- libguestfs-tools
- jq
- `nvidia-smi` for the LM Studio profile
- jq on the Proxmox node for OPNsense guest-exec exitcode checks

Guest baseline for Debian VM profiles is Debian 13 with OpenSSH 10.0 or newer,
amd64, and Docker Compose on the guest. LXC profiles use unprivileged Debian 13
containers with the same OpenSSH floor. OPNsense uses a separate FreeBSD
lifecycle and does not use the shared lab SSH key.

The Proxmox CLI host argument and each guest `name` must be OpenSSH `Host`
aliases, never IP addresses. Define the Proxmox alias in `~/.ssh/config` with
`HostName` set; it must connect as `root` with an SSH key and `BatchMode`. One
shared lab key at `~/.config/blue-zone/ssh/blue-zone_ed25519` is created
when missing and reused for every Debian VM and LXC guest. That key is an Ed25519 identity key, minted with `ssh-keygen -t ed25519`.
Workstation, Proxmox node, and guests must enforce post-quantum KEX
`mlkem768x25519-sha256`. Provision creates the key when missing. To mint it by
hand before the first guest:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/ssh"
chmod 0700 "${home}/ssh"
ssh-keygen -t ed25519 -N "" -f "${home}/ssh/blue-zone_ed25519"
```

When guest `config.json` sets `ip`, blue-zone writes a `Host` block for `name`
into the derived config, `${BLUE_ZONE_HOME}/ssh/config`, with that same
`IdentityFile`. Guests without `ip` still need a hand-written `Host` block with
`HostName` in `~/.ssh/config`. blue-zone passes `-F` to every SSH call and every
rsync call to a guest, so plain `ssh` and `rsync` need `-F` to reach a guest
with `ip`.

## Private configuration

The default workstation tree is:

```text
~/.config/blue-zone/
  ssh/
    blue-zone_ed25519
    blue-zone_ed25519.pub
    config
    known_hosts
  keys/
    age.txt
  shodan/
    secrets.env
  hosts/<pve_host>/
    proxmox/
      secrets.env
      notifications.json
    backups/<epoch>/
    guests/<vmid>/
      config.json
      backup-paths.json
      <service>/secrets.env
      opnsense/secrets.env
      opnsense/config.xml.age
```

Tracked examples are named by profile under `examples/guests/`. Sample
VMIDs and copy steps for each profile are in [docs/guests.md](docs/guests.md).

Set `BLUE_ZONE_HOME` to replace `~/.config/blue-zone`. Use an absolute path.

Create config from the public example tree. Copy each profile under the Proxmox
`Host` alias directory and the VMID you use on that node:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
pve="pve-node"
mkdir -p "${home}/hosts/${pve}/proxmox" \
  "${home}/hosts/${pve}/guests/100" \
  "${home}/hosts/${pve}/guests/101" \
  "${home}/hosts/${pve}/guests/102" \
  "${home}/hosts/${pve}/guests/103" \
  "${home}/hosts/${pve}/guests/200"
cp -a examples/proxmox/. "${home}/hosts/${pve}/proxmox/"
cp -a examples/guests/debian/. "${home}/hosts/${pve}/guests/100/"
cp -a examples/guests/tailscale/. "${home}/hosts/${pve}/guests/101/"
cp -a examples/guests/lmstudio/. "${home}/hosts/${pve}/guests/102/"
cp -a examples/guests/syncthing/. "${home}/hosts/${pve}/guests/103/"
cp -a examples/guests/opnsense/. "${home}/hosts/${pve}/guests/200/"
chmod 0600 \
  "${home}/hosts/${pve}/proxmox/secrets.env" \
  "${home}/hosts/${pve}/guests/100/frigate/secrets.env" \
  "${home}/hosts/${pve}/guests/101/tailscale/secrets.env" \
  "${home}/hosts/${pve}/guests/103/syncthing/secrets.env" \
  "${home}/hosts/${pve}/guests/200/opnsense/secrets.env"
```

Edit those copies. The directory name under `hosts/` is the OpenSSH `Host`
alias and must already define `HostName` and `User root` in `~/.ssh/config`.
Set `name` to the guest SSH alias; when `ip` is set, blue-zone writes that
guest `Host` block into the derived config. blue-zone logs in to Debian and LXC
guests as `root`. Guest `ip` and `gateway` may still use documentation
addresses such as `203.0.113.10`. Do not put operator config in the checkout.

Managed guests set `onboot=1` so they start with the node. Template 9000 is
created with 1 GiB RAM, 1 core, and a disk grown by 18 GiB. An existing template
keeps its size. `guest destroy` refuses templates, so remove an existing template
by hand on the node to recreate it at the current size.

LXC profiles keep a disposable root on the configured storage, `local-lvm` by
default, and persist only profile state under
`/var/lib/blue-zone/guests/<vmid>/<profile>` on the Proxmox host.
OPNsense stays a rebuildable FreeBSD VM; FreeBSD cannot run in LXC.

Root on Proxmox is key-only after `proxmox setup`. Debian and LXC guests all use
the same shared lab key at `~/.config/blue-zone/ssh/blue-zone_ed25519`.
Provision creates that key when missing and installs its public key into each
guest. A run that creates a guest, and a destroy, clear that guest's alias and
HostName from `known_hosts`. For a local lab it is fine to point the Proxmox
`Host` at that same `IdentityFile` too.

Example `~/.ssh/config` entry for the Proxmox node:

```text
Host pve-node
  HostName 203.0.113.10
  User root
  IdentityFile ~/.config/blue-zone/ssh/blue-zone_ed25519
```

`BACKUPS_DIR` can override the backup output directory.

Every completed backup contains `manifest.json` with the epoch, guest type,
provider, and source paths. See [docs/restore.md](docs/restore.md) before
relying on a backup.

## Portability

Copy `${BLUE_ZONE_HOME}` to another workstation as a directory or tar archive
with modes kept, so the `0600` secrets stay `0600`. The default home is
`~/.config/blue-zone`:

```bash
# old workstation
tar -C ~/.config -cf blue-zone.tar blue-zone
# new workstation, after copying blue-zone.tar
tar -C ~/.config -xpf blue-zone.tar
```

On the new workstation:

1. Set `BLUE_ZONE_HOME` to the absolute path of the copied tree when it is not
   `~/.config/blue-zone`.
2. Confirm OpenSSH is 10.0 or newer so it can load `blue-zone_ed25519`
   and negotiate `mlkem768x25519-sha256`.
3. Confirm `~/.ssh/config` defines each Proxmox `Host` alias with `HostName` and
   `User root`. The derived `${BLUE_ZONE_HOME}/ssh/config` already includes
   `~/.ssh/config`, so `~/.ssh/config` needs no Include line.
4. Run the guest and backup dry runs:

```bash
./scripts/bin/blue-zone.sh guest pve-node 100 --dry-run
./scripts/bin/blue-zone.sh backup pve-node 100 --dry-run
```

## Commands

Start with dry runs:

```bash
./scripts/bin/blue-zone.sh proxmox setup pve-node --dry-run
./scripts/bin/blue-zone.sh guest pve-node 100 --dry-run
./scripts/bin/blue-zone.sh guest pve-node 101 --dry-run
./scripts/bin/blue-zone.sh guest pve-node 102 --dry-run
./scripts/bin/blue-zone.sh guest pve-node 103 --dry-run
./scripts/bin/blue-zone.sh guest pve-node 200 --dry-run
./scripts/bin/blue-zone.sh install pve-node 100 --forgejo --frigate --dry-run
./scripts/bin/blue-zone.sh backup pve-node 100 --dry-run
./scripts/bin/blue-zone.sh backup pve-node 200 --dry-run
```

Run changes:

```bash
./scripts/bin/blue-zone.sh proxmox setup pve-node
./scripts/bin/blue-zone.sh guest pve-node 100
./scripts/bin/blue-zone.sh install pve-node 100 --forgejo --frigate
./scripts/bin/blue-zone.sh compose pve-node 100 create forgejo
./scripts/bin/blue-zone.sh compose pve-node 100 create frigate
./scripts/bin/blue-zone.sh compose pve-node 100 logs frigate
./scripts/bin/blue-zone.sh backup pve-node 100
```

Power an LXC guest on or off without rebuilding it:

```bash
./scripts/bin/blue-zone.sh guest pve-node 101 start
./scripts/bin/blue-zone.sh guest pve-node 101 stop
./scripts/bin/blue-zone.sh guest pve-node 101 restart
```

Destroy only the configured guest:

```bash
./scripts/bin/blue-zone.sh guest pve-node 100 destroy
```

Destroy checks the exact configured name, the `blue-zone` tag, and template
status on the node. A missing guest is success. Query errors, unmanaged guests,
name mismatches, and templates fail closed.

Guests and templates without the managed tag are never adopted. Audit and
handle such resources by hand before use.

Ordinary destroy checks the configured name, the `blue-zone` tag, and
template status. `--force` skips the name check, still requires the managed
tag and non-template status, then provisions. It cannot target a second
VMID. For OPNsense, `--force` also requires an existing
`opnsense/config.xml.age` before replacement.

## Proxmox node setup

`proxmox setup <pve_host>` reads `~/.config/blue-zone/hosts/<pve_host>/proxmox/` and runs:

1. Node harden: chrony, SMART, SSH key-only drop-in, sysctl baseline, daily
   `/etc/pve` config backup, KVM readiness, and host `qemu-guest-agent` when
   the node itself is a VM.
2. Tailscale install and `tailscale up` with `TS_AUTHKEY`.
3. Built-in Proxmox SMTP notifications from `notifications.json` and SMTP
   fields in `secrets.env` via `pvesh`.

Put `TS_AUTHKEY`, `SMTP_PASSWORD`, and optional `SMTP_USERNAME` /
`TS_EXTRA_ARGS` in that host's `proxmox/secrets.env`. Example mailto values use
`alerts@example.test` only; replace them with your addresses.

Harden skips risky auto-lock steps such as firewall or 2FA changes.

## Shodan audit

`scripts/bin/shodan-audit.sh` is a companion tool, not a `blue-zone` subcommand.
It queries Shodan's REST API for a public IPv4 address and flags watched
management ports. Use it to check what the internet already sees after harden
and Tailscale setup.

Requires `curl`, `jq`, and `SHODAN_API_KEY`. Without an IP argument, the script
detects the current public IPv4 address. Without `--scan`, results come from
Shodan's cache and may be hours or days old. `--scan` requests an active scan
and consumes one Shodan scan credit.

```bash
export SHODAN_API_KEY='your-key'
./scripts/bin/shodan-audit.sh
./scripts/bin/shodan-audit.sh 203.0.113.10
./scripts/bin/shodan-audit.sh --scan -y 203.0.113.10
```

## Guest profiles

Profile setup for Debian services, Tailscale LXC, LM Studio LXC, Syncthing LXC,
OPNsense, Compose Make targets, and day-to-day `pct` power control is in
[docs/guests.md](docs/guests.md).

## Verification

```bash
make
make e2e
```

Bare `make` and `make ci` run ShellCheck then Bats. `make e2e` adds
`blue-zone health` for running LXC and OPNsense guests that have local
config. Missing guest configs skip the health step.

No command in the test suite contacts a Proxmox node or destroys a VM.

## Project documents

- [Guest profiles](docs/guests.md)
- [Architecture](docs/architecture.md)
- [Restore guide](docs/restore.md)

Licensed under MIT. See [LICENSE](LICENSE).
