# Restore guide

A backup is useful only after a restore test. Test this process with disposable
service data before relying on it.

## Backup layout

Each completed run is below:

```text
<state home>/backups/<epoch>/
```

The default state home ends in `blue-zone`, so the actual default is:

```text
${XDG_STATE_HOME:-$HOME/.local/state}/blue-zone/backups/<epoch>/
```

Contents:

```text
manifest.json
remote/<guest alias>/<absolute source tree>
local/<absolute source tree>
```

Staging directories ending in `.partial` are incomplete and must not be used.

## Inspect a run

```bash
epoch="${BACKUP_EPOCH:?set BACKUP_EPOCH to the backup epoch}"
backup_run="${BLUE_ZONE_STATE_HOME:-${XDG_STATE_HOME:-${HOME}/.local/state}/blue-zone}/backups/${epoch}"
jq . "${backup_run}/manifest.json"
```

Confirm:

- `epoch` is the intended run
- `guest` is the intended SSH alias
- Every required path appears in `sources.remote`
- The expected files exist below the remote tree

Do not restore from a run with a missing or invalid manifest.

## Restore service data

1. Keep the backup unchanged. Make a separate working copy if files need edits.
2. Stop the stack:

```bash
./scripts/bin/blue-zone.sh compose 100 down
```

3. Preview each transfer. This example restores Forgejo:

```bash
guest="$(jq -er '.guest' "${backup_run}/manifest.json")"
source_dir="${backup_run}/remote/${guest}/opt/blue-zone/data/forgejo/"
rsync -an --delete \
  --rsync-path='sudo -n rsync' \
  "${source_dir}" \
  "${guest}:/opt/blue-zone/data/forgejo/"
```

4. Review the dry-run output. Remove `-n` only when source, destination, and
   deletions are correct.
5. Restore service-specific ownership and permissions according to upstream
   documentation.
6. Start the required service:

```bash
./scripts/bin/blue-zone.sh compose 100 up forgejo
```

7. Check container health and application data before reopening access.

## Local selected paths

Selected local files retain their absolute tree below `local/`. Copy them to a
new path first. Compare content and permissions before replacing an active
file.

## What is not covered

The path backup is not a whole-VM backup and is not a block-device image. It
does not replace Proxmox backups, database-native exports, encrypted off-site
copies, or retention policy.

The optional data disk is never formatted or copied as a raw device by
blue-zone. Only paths named in `backup.json` are copied.
