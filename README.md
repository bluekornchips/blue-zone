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
- Rebuildable OPNsense router from a golden template, example VMID 200

Operator walkthroughs for those profiles live in
[docs/guests.md](docs/guests.md). Operator identity, addresses, SSH keys, and
backup output stay outside the checkout.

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
Define the Proxmox alias in SSH config with `HostName` set; it must connect as
`root` with an SSH key and `BatchMode`. One shared lab key at
`~/.config/blue-zone/ssh/blue-zone_ed25519` is created when missing and reused for
every Debian VM and LXC guest. When guest `config.json` sets `ip`, blue-zone
writes a marked guest `Host` block into `${BLUE_ZONE_SSH_CONFIG:-~/.ssh/config}`
with that same `IdentityFile`. Guests without `ip` still need a hand-written
guest `Host` block that points at the shared key.

## Private configuration

The default workstation tree is:

```text
~/.config/blue-zone/
  ssh/
    blue-zone_ed25519
    blue-zone_ed25519.pub
  backups/<epoch>/
  proxmox/
    secrets.env
    notifications.json
  guests/<vmid>/
    config.json
    backup-paths.json
    <service>/secrets.env
    opnsense/secrets.env
    opnsense/config.xml.age
```

Guest identity used to live in `guest.json`. Rename that file to `config.json`
when updating an existing home tree.

Tracked examples are named by profile under `examples/guests/`. Sample
VMIDs and copy steps for each profile are in [docs/guests.md](docs/guests.md).

Set `BLUE_ZONE_HOME` to replace `~/.config/blue-zone`. Use an absolute path.

Create config from the public example tree. Copy each profile into the VMID
directory you use on Proxmox:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/proxmox" \
  "${home}/guests/100" \
  "${home}/guests/101" \
  "${home}/guests/102" \
  "${home}/guests/103" \
  "${home}/guests/200"
cp -a examples/proxmox/. "${home}/proxmox/"
cp -a examples/guests/debian/. "${home}/guests/100/"
cp -a examples/guests/tailscale/. "${home}/guests/101/"
cp -a examples/guests/lmstudio/. "${home}/guests/102/"
cp -a examples/guests/syncthing/. "${home}/guests/103/"
cp -a examples/guests/opnsense/. "${home}/guests/200/"
chmod 0600 \
  "${home}/proxmox/secrets.env" \
  "${home}/guests/100/frigate/secrets.env" \
  "${home}/guests/101/tailscale/secrets.env" \
  "${home}/guests/103/syncthing/secrets.env" \
  "${home}/guests/200/secrets.env" \
  "${home}/guests/200/opnsense/secrets.env"
```

Edit those copies. Set `pve_host` to an OpenSSH `Host` alias that already
defines `HostName` and `User root` in `~/.ssh/config`. Set `name` to the guest
SSH alias; when `ip` is set, blue-zone writes that guest `Host` block for you.
For debian and LXC guests, SSH `User` must be `root`. Guest `ip` and `gateway`
may still use documentation addresses such as `203.0.113.10`. Do not put
operator config in the checkout.

Managed guests start at boot (`onboot=1`). Template 9000 is baked lean: 1 GiB
RAM, 1 core, and the cloud image grown by 8 GiB. An existing larger template
is not resized; destroy and recreate that template if you want the new size.

LXC profiles keep a disposable root on `local-lvm` and persist only profile
state under `/var/lib/blue-zone/guests/<vmid>/<profile>` on the Proxmox host.
OPNsense stays a rebuildable FreeBSD VM; FreeBSD cannot run in LXC.

Root on Proxmox is key-only. Debian and LXC guests all use the same shared lab
key at `~/.config/blue-zone/ssh/blue-zone_ed25519`. Provision creates that key when
missing, installs the public key into each guest, and clears stale
`known_hosts` entries for the guest alias and IP on reconnect. For a local lab
it is fine to point the Proxmox `Host` at that same `IdentityFile` too.

Example SSH config for the Proxmox node. Guest blocks with `ip` set are written
by blue-zone and reuse the shared key:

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

## Commands

Start with dry runs:

```bash
./scripts/bin/blue-zone.sh proxmox setup pve-node --dry-run
./scripts/bin/blue-zone.sh guest 100 --dry-run
./scripts/bin/blue-zone.sh guest 101 --dry-run
./scripts/bin/blue-zone.sh guest 102 --dry-run
./scripts/bin/blue-zone.sh guest 103 --dry-run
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

Power an LXC guest on or off without rebuilding it:

```bash
./scripts/bin/blue-zone.sh guest 101 start
./scripts/bin/blue-zone.sh guest 101 stop
./scripts/bin/blue-zone.sh guest 101 restart
```

Destroy only the configured guest:

```bash
./scripts/bin/blue-zone.sh guest 100 destroy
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

`proxmox setup <pve_host>` reads `~/.config/blue-zone/proxmox/` and runs:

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

Run the full local gate:

```bash
make check
```

This runs formatting, ShellCheck, and Bats.

No command in the test suite contacts a Proxmox node or destroys a VM.

## Project documents

- [Guest profiles](docs/guests.md)
- [Architecture](docs/architecture.md)
- [Restore guide](docs/restore.md)

Licensed under MIT. See [LICENSE](LICENSE).
