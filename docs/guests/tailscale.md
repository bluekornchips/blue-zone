# Tailscale exit node and LAN routes

Keep Tailscale off OPNsense. LAN routing belongs on the dedicated unprivileged
LXC profile. Example tree:
[examples/guests/tailscale](../../examples/guests/tailscale).

The CT root is disposable. Node identity lives on the host bind mount at
`/var/lib/blue-zone/guests/<vmid>/tailscale`, mounted to `/var/lib/tailscale`
inside the CT.

Set `type` to `lxc` and `profile` to `tailscale` in `config.json`. Put
`TS_AUTHKEY` in `guests/<vmid>/tailscale/secrets.env`. Enable behavior with
the `services` array:

```json
"ip": "203.0.113.51/24",
"services": ["exit", "frigate"]
```

- `exit` advertises exit-node and the LAN network derived from `ip`, tagged
  `tag:exit`. Example: `203.0.113.51/24` advertises `203.0.113.0/24`.
- `frigate` runs Tailscale Serve inside the CT to
  `https+insecure://` plus the Proxmox host's resolved address on port
  `8971`. No target field to set; the host address comes from `pve_host`.
  This is container side serve. Host side Serve for Frigate remains documented in
  [debian.md](debian.md).

Either service can stand alone. Both can be set together. Optional
`TS_EXTRA_ARGS` in secrets.env is only for flags not covered by those
services.

Then:

```bash
vmid=101
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
mkdir -p "${home}/guests/${vmid}"
cp -a examples/guests/tailscale/. "${home}/guests/${vmid}/"
chmod 600 "${home}/guests/${vmid}/tailscale/secrets.env"
./scripts/bin/blue-zone.sh guest "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest "${vmid}"
```

Replace documentation addresses with real LAN values. Approve the exit node,
subnet routes, and the `tag:exit` grant in the Tailscale admin console.

On a host that already runs Tailscale:

```bash
ssh blue-home 'LAN_CIDR=203.0.113.0/24 bash -s' \
  < scripts/remote/tailscale-exit-node.sh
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
CT network namespace, passes only `/dev/net/tun`, and runs `tailscale up` with
operator secrets. `--force` destroys only the managed CT root and keeps the
bind mount.
