# Debian services and Frigate

Debian service guests run Docker Compose under `/opt/blue-zone/data/<service>/`.
Example tree: [examples/guests/debian](../../examples/guests/debian).

## Data disk behavior

`data_disk` is optional on Debian guests. It must name an absolute device below
`/dev`, be unmounted on the node, and contain a filesystem UUID.

Provisioning compares the resolved device identity exactly. It does not format
the device. A newly cloned guest gets the device only after all preflight
checks pass. Cleanup and destroy detach `scsi2` before deleting a guest that
was created or selected by this tool.

## Service layout

Each supported service owns its own directory:

```text
config/service/<name>/docker-compose.yaml
config/service/<name>/  # other service-specific files
```

The Docker Compose examples are Forgejo and Frigate with two generic cameras.
Tailscale and LM Studio are LXC guest profiles provisioned by `guest`, not Compose
install targets. Frigate uses the official standard
`ghcr.io/blakeblackshear/frigate:stable` image and the basic Docker Compose
layout from its installation guide. Forgejo publishes SSH and HTTP on
`127.0.0.1` inside the guest with `INSTALL_LOCK` and SQLite enabled on first
boot. Reach it through the guest host or a reverse proxy, and create the
initial admin user with `docker exec -u 1000:1000 forgejo forgejo admin user create --admin`.

Workstation environment variables do not reach Compose over SSH. Each service
Compose run uses that service's staging directory as the project directory.
Frigate loads a guest `secrets.env` beside its compose file through its
tracked `env_file` declaration. Forgejo does not.

Install pushes every file below
`~/.config/blue-zone/hosts/<pve_host>/guests/<vmid>/<service>/` onto
the guest at the matching path below `/opt/blue-zone/data/<service>/`. No local
override directory means nothing extra is pushed for that service.

## Frigate secrets

Frigate camera URLs are secrets. Copy the tracked example, fill full quality
and low resolution RTSP URLs for each camera, then install:

```bash
vmid=100
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/pve-node/guests/${vmid}/frigate"
cp examples/guests/debian/frigate/secrets.env \
  "${home}/hosts/pve-node/guests/${vmid}/frigate/secrets.env"
chmod 600 "${home}/hosts/pve-node/guests/${vmid}/frigate/secrets.env"
```

```bash
FRIGATE_CAMERA_1_URL=rtsp://viewer:CHANGEME@cam1.example.test/stream
FRIGATE_CAMERA_1_SUB_URL=rtsp://viewer:CHANGEME@cam1.example.test/stream_sub
FRIGATE_CAMERA_2_URL=rtsp://viewer:CHANGEME@cam2.example.test/stream
FRIGATE_CAMERA_2_SUB_URL=rtsp://viewer:CHANGEME@cam2.example.test/stream_sub
```

Tracked `config.yaml` uses those env vars as-is. No path rewriting.
go2rtc pulls each Reolink RTSP stream once with `#backchannel=0`, then Frigate
restreams from go2rtc for detect, record, audio, and live view. Live view
prefers the substream for the grid and keeps the main stream for HD playback.
Recordings keep two days of motion history, fourteen days of detections, and
thirty days of person alerts. Snapshots, audio events, and semantic search
run on the same guest.

Debian guests use `cpu: host` so AVX2 reaches the guest. Optional
`pci_device` such as `0000:00:02.0` attaches an Intel UHD 630 with
`machine: q35` and `hostpci0`. On that path the host binds the iGPU to
`vfio-pci`, the guest boots `linux-image-amd64` with `firmware-intel-graphics`,
and Frigate uses OpenVINO on GPU plus `preset-intel-qsv-h264` for decode.

```bash
make deploy PVE_HOST=pve-node VMID=100 SERVICE=frigate
```

Install skips a guest file whose SHA-256 digest already matches the local file.
When a tracked file differs, use `--force` to overwrite it. An interactive
confirmation prompt shares stdin with the install metadata loop and is not a
reliable path.

On first boot with no users, Frigate prints an admin password to the container
log. Read it with:

```bash
./scripts/bin/blue-zone.sh compose pve-node 100 logs frigate
```

Log in as `admin` with that password, then set your own under Settings > Users.
Tracked config keeps `auth.reset_admin_password: false` so later starts keep
your password. Set it true only to recover a lost password, reinstall, recreate
the container, read the new password from the log, then set it false again.

Tracked Frigate assumes `pci_device` and `/dev/dri/renderD128` for OpenVINO
on GPU plus Intel QSV decode. After live view works, draw camera-specific
motion masks and zones in the Frigate UI for trees, roads, and sky so false
detections and unnecessary inference drop further.

## Tailscale Serve for Frigate

Publish Frigate through the Tailscale LXC profile `frigate` service. See
[tailscale.md](tailscale.md).

## Compose commands

Install stages each selected service under `/opt/blue-zone/data/<name>/` on
the guest, with `docker-compose.yaml` next to that service's data and config.
When the guest has a data disk with a filesystem UUID, cloud-init also creates
`/root/blue-zone` as a symlink to `/opt/blue-zone/data`. Without a data disk,
use `/opt/blue-zone/data` directly. The `compose` command creates, destroys,
starts, stops, restarts, or tails one named service, or every supported
install service that has a workstation override directory under the guest
tree, through the same SSH transport as other guest work.
`create` builds the container if missing then starts it; `destroy` removes
it; `start`, `stop`, and `restart` act on an existing container without
creating or removing it. `compose logs` needs a service name. Provisioned VMs
start with the Proxmox host, Docker starts with the guest, and services use
Compose restart policies.

Make targets route to the CLI for Docker Compose on Debian service guests:

```bash
make deploy PVE_HOST=pve-node VMID=100 SERVICE=frigate
make create PVE_HOST=pve-node VMID=100
make logs PVE_HOST=pve-node VMID=100 SERVICE=frigate
make stop PVE_HOST=pve-node VMID=100
make start PVE_HOST=pve-node VMID=100
make restart PVE_HOST=pve-node VMID=100 SERVICE=frigate
make destroy PVE_HOST=pve-node VMID=100
```

`create`, `destroy`, `start`, `stop`, `restart`, `logs`, and `deploy` require
`PVE_HOST=` and `VMID=`. `logs` also requires `SERVICE=`, and `deploy` requires
it on a Debian guest. On a Debian guest, `make deploy` runs `install --force`
and then `compose create`, joined with `&&`, so compose runs only after install
succeeds. On an `lxc` guest, `make deploy` runs `guest <pve_host> <vmid> --force`
instead.

On a Debian service guest, `make start`, `make stop`, and `make restart` only
act on Compose containers inside the guest, never on the Proxmox VM itself.
Make reads `type` from `config.json`, so the same targets against an `lxc`
guest control the container instead. See
[LXC power control](../guests.md#day-to-day-lxc-power-control).
