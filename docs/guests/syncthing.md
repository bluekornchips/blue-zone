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

Set `type` to `lxc` and `profile` to `syncthing` in `config.json`. Put
`SYNCTHING_GUI_PASSWORD` in `guests/<vmid>/syncthing/secrets.env`.

```bash
vmid=103
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
mkdir -p "${home}/guests/${vmid}"
cp -a examples/guests/syncthing/. "${home}/guests/${vmid}/"
chmod 600 "${home}/guests/${vmid}/syncthing/secrets.env"
./scripts/bin/blue-zone.sh guest "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest "${vmid}"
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
