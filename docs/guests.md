# Guest profiles

Operator walkthroughs for managed VMs and LXC containers. Read
[README.md](../README.md) for requirements, private config layout, the shared
`ed25519` lab SSH key, and CLI commands. See
[architecture.md](architecture.md) for design and [restore.md](restore.md) for
backup restore.

Tracked examples live under `examples/guests/<name>/`. Copy each tree into
`~/.config/blue-zone/hosts/<pve_host>/guests/<vmid>/` for the Proxmox `Host`
alias and VMID you assign on that node. The runtime home is keyed by host then
VMID; example directory names are profile labels only.

| Profile         | Example tree                                              | Sample VMID |
| --------------- | --------------------------------------------------------- | ----------- |
| Debian services | [examples/guests/debian](../examples/guests/debian)       | 100         |
| Tailscale LXC   | [examples/guests/tailscale](../examples/guests/tailscale) | 101         |
| LM Studio LXC   | [examples/guests/lmstudio](../examples/guests/lmstudio)   | 102         |
| Syncthing LXC   | [examples/guests/syncthing](../examples/guests/syncthing) | 103         |
| Mullvad LXC     | [examples/guests/mullvad](../examples/guests/mullvad)     | 104         |
| Webhost LXC     | [examples/guests/webhost](../examples/guests/webhost)     | 105         |
| OPNsense        | [examples/guests/opnsense](../examples/guests/opnsense)   | 200         |

## Guides

- [Debian services and Frigate](guests/debian.md)
- [Tailscale exit node and LAN routes](guests/tailscale.md)
- [Bring-your-own Mullvad WireGuard](guests/mullvad.md)
- [LM Studio with shared NVIDIA GPU](guests/lmstudio.md)
- [Syncthing sync hub](guests/syncthing.md)
- [Local web host with Cloudflare Tunnel and Access](guests/webhost.md)
- [OPNsense rebuildable router](guests/opnsense.md)

## Day-to-day LXC power control

To stop, start, or reboot a managed LXC, use the guest command. It uses the
Proxmox host alias from the CLI path and runs `pct` on that node:

```bash
./scripts/bin/blue-zone.sh guest pve-node 101 stop
./scripts/bin/blue-zone.sh guest pve-node 101 start
./scripts/bin/blue-zone.sh guest pve-node 101 restart
```

`restart` maps to `pct reboot`. Add `--dry-run` to print the action without
touching the node. `make stop PVE_HOST=pve-node VMID=101`,
`make start PVE_HOST=pve-node VMID=101`, and
`make restart PVE_HOST=pve-node VMID=101` route to the same commands for `lxc`
guests.

Managed guests also use `onboot=1`, so they start with the Proxmox host.
Use `./scripts/bin/blue-zone.sh guest <pve_host> <vmid> destroy` or `--force`
when you need a guarded destroy or full rebuild, not day-to-day power control.
