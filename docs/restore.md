# Restore guide

A backup is useful only after a restore test. Test this process with disposable
service data before relying on it.

## Backup layout

Each completed run is below:

```text
~/.config/blue-zone/hosts/<pve_host>/backups/<epoch>/
```

Set `BLUE_ZONE_HOME` or `BACKUPS_DIR` to replace that path.

Contents for the `paths` provider:

```text
manifest.json
remote/<guest alias>/<absolute source tree>
local/<absolute source tree>
```

Contents for the `opnsense` provider:

```text
manifest.json
opnsense/config.xml.age
opnsense/meta.json
```

`manifest.json` records `epoch`, `guest`, `type`, `provider`, and sources.
`meta.json` records checksum, retention, the configured `include_rrd`
preference, and a recorded `suitable_for_full_restore` value. Those fields are
not an inspection result; treat an isolated restore test as the check of
suitability.

Staging directories ending in `.partial` are incomplete and must not be used.

## Inspect a run

```bash
pve_host="${PVE_HOST:?set PVE_HOST to the Proxmox Host alias}"
epoch="${BACKUP_EPOCH:?set BACKUP_EPOCH to the backup epoch}"
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
backup_run="${BACKUPS_DIR:-${home}/hosts/${pve_host}/backups}/${epoch}"
jq . "${backup_run}/manifest.json"
```

Confirm:

- `epoch` is the intended run
- `guest` is the intended SSH alias
- `type` and `provider` match the guest
- For `paths`, every required path appears in `sources.remote`
- For `opnsense`, `opnsense/config.xml.age` and `meta.json` exist
- The expected files exist below the remote tree when using `paths`

Do not restore from a run with a missing or invalid manifest.

## Restore service data

1. Keep the backup unchanged. Make a separate working copy if files need edits.
2. Stop the service this restore will overwrite:

```bash
./scripts/bin/blue-zone.sh compose pve-node 100 stop forgejo
```

3. Preview each transfer. This example restores Forgejo:

```bash
guest="$(jq -er '.guest' "${backup_run}/manifest.json")"
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
ssh_config="${home}/ssh/config"
identity="${home}/ssh/blue-zone_mldsa44_ed25519"
source_dir="${backup_run}/remote/${guest}/opt/blue-zone/data/forgejo/"
rsync -an --delete -e "ssh -F ${ssh_config} -i ${identity} -o BatchMode=yes -l root" \
  "${source_dir}" \
  "${guest}:/opt/blue-zone/data/forgejo/"
```

4. Review the dry-run output. Remove `-n` only when source, destination, and
   deletions are correct.
5. Restore service-specific ownership and permissions according to upstream
   documentation.
6. Start the required service:

```bash
./scripts/bin/blue-zone.sh compose pve-node 100 start forgejo
```

7. Check container health and application data before reopening access.

LM Studio model blobs live on the Proxmox host bind mount under
`/var/lib/blue-zone/guests/<vmid>/lmstudio` and are not part of the default
backup. After an LXC `--force` rebuild, models remain on that bind path. Pull
models again only when that host directory was lost.

Tailscale node state lives under `/var/lib/blue-zone/guests/<vmid>/tailscale`
on the host, mounted to `/var/lib/tailscale` in the CT. Path backups that list
`/var/lib/tailscale` capture the CT mount path over guest SSH into the backup
tree under `remote/<alias>/var/lib/tailscale/`. Restore that host bind path
before re-running provision when identity must be preserved; otherwise a fresh
`TS_AUTHKEY` login is required. `--force` keeps the host bind path intact.

## Local selected paths

Selected local files retain their absolute tree below `local/`. Copy them to a
new path first. Compare content and permissions before replacing an active
file.

## Restore OPNsense config

1. Take and verify a fresh API backup. Capture the run path printed as
   `run_backup:: wrote ...`, then inspect that exact directory:

```bash
./scripts/bin/blue-zone.sh backup pve-node 200
# Set backup_run to the path printed by run_backup:: wrote
jq . "${backup_run}/manifest.json"
jq . "${backup_run}/opnsense/meta.json"
```

2. Confirm the manifest guest and provider match the intended router, and that
   the checksum in `meta.json` matches the intended configuration. An isolated
   restore test is the check of suitability, not the recorded
   `suitable_for_full_restore` field alone.
3. Copy the encrypted file into the guest tree if needed:

```bash
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
cp "${backup_run}/opnsense/config.xml.age" \
  "${home}/hosts/pve-node/guests/200/opnsense/config.xml.age"
chmod 0600 \
  "${home}/hosts/pve-node/guests/200/opnsense/config.xml.age"
```

4. Restore-test on isolated bridges first. Clone from the golden template onto
   disposable bridges, restore config, then verify:

- QEMU Guest Agent responds
- LAN and WAN assignments
- Kea DHCP
- Unbound DNS
- Firewall rules
- Expected management address

5. For production replacement, confirm console access, then run the guarded
   replacement:

```bash
./scripts/bin/blue-zone.sh guest pve-node 200 --force
```

6. After restore, verify LAN, WAN, DHCP, DNS, firewall, management access,
   notifications, and the dedicated Tailscale route before starting dependent
   guests.

If guest-agent execution fails during restore, the restore ISO stays attached
with plaintext `config.xml` for the console importer. Use that importer, then
detach and remove the ISO from the node.

## What is not covered

The path backup is not a whole-VM backup and is not a block-device image. It
does not replace Proxmox backups, database-native exports, encrypted off-site
copies, or retention policy.

The optional data disk is never formatted or copied as a raw device by
blue-zone. For the `paths` provider, configured remote paths come from
`backup-paths.json`, and the CLI can also copy explicitly selected workstation
paths into `local/`. OPNsense RRD telemetry is not stripped by default; when
RRD tags appear, backup only warns. Exclude RRD at the OPNsense source when
that data must stay out of the encrypted file.
