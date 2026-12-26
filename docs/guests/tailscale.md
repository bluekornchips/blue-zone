# Tailscale exit node and LAN routes

Keep Tailscale off OPNsense. LAN routing belongs on the dedicated unprivileged
LXC profile. Example tree:
[examples/guests/tailscale](../../examples/guests/tailscale).

The CT root is disposable. Node identity lives on the host bind mount at
`/var/lib/blue-zone/guests/<vmid>/tailscale`, mounted to `/var/lib/tailscale`
inside the CT.

Set `type` to `lxc` and `profile` to `tailscale` in `config.json`. Put
`TS_AUTHKEY` in `hosts/<pve_host>/guests/<vmid>/tailscale/secrets.env`. Enable
behavior with
the `services` object:

```json
"ip": "203.0.113.51/24",
"services": {
  "exit": true
}
```

`exit` is a boolean gate and defaults to `false` when absent. `frigate` is
optional: set it to another guest's VMID when this CT should Serve that guest's
Frigate UI; omit the key to disable Serve.

- `exit: true` advertises exit-node and the LAN network derived from `ip`,
  tagged `tag:exit`. Example: `203.0.113.51/24` advertises `203.0.113.0/24`.
- `frigate: <vmid>` runs Tailscale Serve inside the CT to
  `https+insecure://` plus that Frigate guest's LAN IP on port `8971`.
  The address comes from `ip` in `hosts/<pve_host>/guests/<vmid>/config.json`. The tracked
  Tailscale example tree does not enable this; set it only when you also run a
  Frigate guest.

Either service can stand alone. Optional `TS_EXTRA_ARGS` in secrets.env is only
for flags not covered by those services. For private internet egress using an
existing VPN account, see [Mullvad WireGuard](mullvad.md).

Then:

```bash
vmid=101
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/pve-node/guests/${vmid}"
cp -a examples/guests/tailscale/. "${home}/hosts/pve-node/guests/${vmid}/"
chmod 600 "${home}/hosts/pve-node/guests/${vmid}/tailscale/secrets.env"
./scripts/bin/blue-zone.sh guest pve-node "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest pve-node "${vmid}"
```

Replace documentation addresses with real LAN values. Approve the exit node,
subnet routes, and the `tag:exit` grant in the Tailscale admin console.

On a host that already runs Tailscale:

```bash
scp scripts/remote/tailscale-exit-node.sh linux-host:/tmp/tailscale-exit-node.sh
ssh linux-host 'LAN_CIDR=203.0.113.0/24 bash /tmp/tailscale-exit-node.sh'
```

Paste
[acl.example.json](../../examples/guests/tailscale/tailscale/acl.example.json)
into the tailnet Access Controls editor, swap placeholder identities for real
tailnet logins, run the policy tester, then save. This repo does not manage
ACLs. Tag app hosts with `tag:app`; exit advertising uses `tag:exit`.

On clients that should use the remote LAN, enable route acceptance. The client
option `exit-node-allow-lan-access` keeps that client's own LAN reachable while
using the exit node. The advertised route exposes the remote LAN; the client
option preserves the client's local LAN.

Provision installs the native Tailscale package, enables forwarding inside the
CT network namespace, passes `/dev/net/tun`, and runs `tailscale up` with
operator secrets. `--force` destroys only the managed CT root and keeps the
bind mount.
