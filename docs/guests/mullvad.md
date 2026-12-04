# Bring-your-own Mullvad WireGuard

Use an existing Mullvad account to run a Tailscale exit node behind one pinned
Mullvad WireGuard relay. This does not use the Mullvad app or Tailscale's billed
Mullvad add-on.

## Create the guest

Copy the dedicated example tree:

```bash
vmid=104
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/pve-node/guests/${vmid}"
cp -a examples/guests/mullvad/. "${home}/hosts/pve-node/guests/${vmid}/"
chmod 600 "${home}/hosts/pve-node/guests/${vmid}/mullvad/secrets.env"
```

Set real network and Proxmox values in `config.json`, then put the Tailscale
auth key in `mullvad/secrets.env`.

## Generate the WireGuard config

1. Sign in to Mullvad's
   [WireGuard config generator](https://mullvad.net/account/wireguard-config).
2. Generate one Linux WireGuard config for the relay you want. Select IPv4 and
   enable Mullvad's kill switch.
3. Save it beside the Tailscale secrets:

```bash
vmid=104
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
install -m 600 ~/Downloads/se-got-wg-001.conf \
  "${home}/hosts/pve-node/guests/${vmid}/mullvad/mullvad.conf"
```

blue-zone installs this file verbatim. It does not filter, merge, or add
settings. `mullvad.conf` contains a private key and is ignored by git. A
placeholder is tracked at
[mullvad.conf.example](../../examples/guests/mullvad/mullvad/mullvad.conf.example).

Provision or rebuild the guest:

```bash
./scripts/bin/blue-zone.sh guest pve-node 104 --dry-run
./scripts/bin/blue-zone.sh guest pve-node 104
```

## How it works

1. Installs Tailscale and enables forwarding.
2. Installs the supplied Mullvad config and starts `wg-quick@wg-mullvad`.
3. Brings Tailscale up as an exit node.

The CT uses Mullvad as its default internet route. Tailscale clients entering
through the exit node therefore leave through Mullvad. Mullvad's generated kill
switch blocks fallback to the normal WAN if the tunnel fails. The exit node is
unreachable over Tailscale while that kill switch is active and Mullvad is
down.

## Traffic path

```text
Tailscale client
  -> WireGuard to this CT
  -> Tailscale exit-node forwarding
  -> Mullvad WireGuard
  -> Internet
```

The generated config pins one relay, so its public egress IP stays stable until
Mullvad changes or retires that relay or you replace the config.

## Verify

Inside the exit CT:

```bash
wg show wg-mullvad
tailscale status
```

From a client using this Tailscale exit node:

1. Confirm the public IP belongs to Mullvad.
2. Stop `wg-quick@wg-mullvad` in the CT and confirm the exit node fails closed.
3. Start the unit to recover.

## Operations

- Re-running `guest` on an existing managed CT reinstalls the supplied
  `mullvad.conf` and brings Tailscale up again. Use `guest --force` when the
  disposable root itself must be rebuilt.
- If WireGuard fails, inspect
  `journalctl -u wg-quick@wg-mullvad` inside the guest.
- To change relay, generate a replacement `mullvad.conf` and re-run `guest`.
