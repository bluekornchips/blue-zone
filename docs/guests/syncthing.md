# Syncthing sync hub

Always-on Syncthing peer for LAN and Tailscale clients. Example tree:
[examples/guests/syncthing](../../examples/guests/syncthing).

This profile keeps Docker nesting off. Provision installs Syncthing from the
official apt repo, runs it under a dedicated system user, and only changes GUI
settings: listen on `0.0.0.0:8384` and set the admin password from secrets.
Folders, devices, and relays stay Syncthing defaults. Manage them in the GUI.

The CT root is disposable. Syncthing home lives on the host bind mount at
`/var/lib/blue-zone/guests/<vmid>/syncthing`, mounted to `/var/lib/syncthing`
inside the CT. Device ID and the default folder survive `--force`.

Keep Syncthing folder paths under `/var/lib/syncthing` so synced files stay on
that bind. Paths outside the bind land on the disposable CT rootfs instead.

## Host storage for the bind

`config.json` only names `state_path`. It does not attach a block device. By
default that host directory lives on the Proxmox root filesystem, so a large or
hostile sync can fill the node. Put a sized volume under `state_path` before
provision, then persist it in `/etc/fstab`.

Example on the Proxmox node after creating and formatting a dedicated partition:

```bash
vmid=103
state="/var/lib/blue-zone/guests/${vmid}/syncthing"
mkdir -p "${state}"
# UUID from blkid /dev/sdXN after mkfs.ext4
echo "UUID=<uuid> ${state} ext4 defaults,nofail 0 2" >>/etc/fstab
mount "${state}"
chown -h 100000:100000 "${state}"
chmod 0750 "${state}"
```

`rootfs_gb` only sizes the disposable CT root. It does not cap sync data.

Set `type` to `lxc` and `profile` to `syncthing` in `config.json`. Put
`SYNCTHING_GUI_PASSWORD` in
`hosts/<pve_host>/guests/<vmid>/syncthing/secrets.env`.

```bash
vmid=103
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/pve-node/guests/${vmid}"
cp -a examples/guests/syncthing/. "${home}/hosts/pve-node/guests/${vmid}/"
chmod 600 "${home}/hosts/pve-node/guests/${vmid}/syncthing/secrets.env"
./scripts/bin/blue-zone.sh guest pve-node "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest pve-node "${vmid}"
```

Replace documentation addresses with real LAN values. Provision prints the
device ID. Open the GUI and log in as `admin`:

```bash
# From an allowlisted LAN or Tailscale client
open "http://203.0.113.53:8384"
```

Pair phones and PCs in the GUI. Mark this hub as Introducer on clients if you
want the hub to introduce peers. Leave Synology out of the Syncthing cluster;
schedule backups of the host bind path or guest `/var/lib/syncthing` only.

Gate TCP `22000`, UDP `22000`, and TCP `8384` on the firewall so only approved
hosts can reach sync and the GUI. Prefer Tailscale or LAN access; do not expose
the GUI to the public internet.
