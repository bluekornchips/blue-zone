# OPNsense rebuildable router

Example tree:
[examples/guests/opnsense](../../examples/guests/opnsense).

OPNsense has no reliable stock unattended installer. Bake a managed golden
template once from a checksum-pinned official ISO, install and enable
`os-qemu-guest-agent`, mark the VM as a template named
`blue-zone-opnsense-cloud` with the `blue-zone` tag, then point `config.json`
`template` at that VMID.

Example defaults: 4 GiB RAM, 2 cores, early `startup` order, two VirtIO NICs
with `net0` as LAN and `net1` as WAN. Bridge names stay private. IPs, DHCP,
DNS, firewall, and plugin state come only from encrypted `config.xml`.

```bash
vmid=200
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/pve-node/guests/${vmid}"
cp -a examples/guests/opnsense/. "${home}/hosts/pve-node/guests/${vmid}/"
chmod 600 "${home}/hosts/pve-node/guests/${vmid}/opnsense/secrets.env"
# Place age-encrypted config at hosts/pve-node/guests/${vmid}/opnsense/config.xml.age
./scripts/bin/blue-zone.sh guest pve-node "${vmid}" --dry-run
./scripts/bin/blue-zone.sh backup pve-node "${vmid}" --dry-run
```

Restore decrypts with `AGE_IDENTITY`, or `keys/age.txt` under the blue-zone home
when unset. It uploads the XML to the node over SSH, installs `/conf/config.xml`
through the guest agent, then reboots. If guest-exec fails,
use the console importer with the attached ISO as the manual fallback.

`--force` for OPNsense is controlled downtime. It verifies
`opnsense/config.xml.age` exists under the guest tree, destroys only the exact
managed VMID, clones the template, restores config, then stops on any failed
gate. Test restore on isolated bridges before production cutover.
