# Tailscale exit node and LAN routes

Keep Tailscale off OPNsense. LAN routing belongs on the dedicated unprivileged
LXC profile. Example tree:
[examples/guests/tailscale](../../examples/guests/tailscale).

The CT root is disposable. Node identity lives on the host bind mount at
`/var/lib/blue-zone/guests/<vmid>/tailscale`, mounted to `/var/lib/tailscale`
inside the CT.

Set `type` to `lxc` and `profile` to `tailscale` in `config.json`, put
`TS_AUTHKEY` and route args in `guests/<vmid>/tailscale/secrets.env`, then:

```bash
vmid=101
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
mkdir -p "${home}/guests/${vmid}"
cp -a examples/guests/tailscale/. "${home}/guests/${vmid}/"
chmod 600 "${home}/guests/${vmid}/tailscale/secrets.env"
./scripts/bin/blue-zone.sh guest "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest "${vmid}"
```

Example `TS_EXTRA_ARGS`:

```bash
TS_EXTRA_ARGS="--advertise-exit-node --advertise-routes=203.0.113.0/24 --advertise-tags=tag:exit"
```

Replace `203.0.113.0/24` with the real LAN CIDR. Approve the exit node,
subnet routes, and the `tag:exit` grant in the Tailscale admin console.

Paste
[acl.example.json](../../examples/guests/tailscale/tailscale/acl.example.json)
into the tailnet Access Controls editor, swap placeholder identities for real
tailnet logins, run the policy tester, then save. This repo does not manage
ACLs. Tag app hosts with `tag:app`; the exit-node example already advertises
`tag:exit`.

On clients that should use the remote LAN, enable route acceptance. The client
option `exit-node-allow-lan-access` keeps that client's own LAN reachable while
using the exit node. The advertised route exposes the remote LAN; the client
option preserves the client's local LAN.

Provision installs the native Tailscale package, enables forwarding inside the
CT network namespace, passes only `/dev/net/tun`, and runs `tailscale up` with
operator secrets. `--force` destroys only the managed CT root and keeps the
bind mount.
