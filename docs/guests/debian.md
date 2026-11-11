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
`127.0.0.1` inside the guest. Reach it through the guest host or a reverse
proxy. After the first-run wizard, set `INSTALL_LOCK` in the Forgejo config.

Workstation environment variables do not reach Compose over SSH. Each service
Compose run uses that service's staging directory as the project directory, so
a guest `secrets.env` next to that service's compose file is loaded for that
service.

Install pushes every file below `~/.config/blue-zone/guests/<vmid>/<service>/` onto
the guest at the matching path below `/opt/blue-zone/data/<service>/`. No local
override directory means nothing extra is pushed for that service.

## Frigate secrets

Frigate camera URLs are secrets. Copy the tracked example, fill full quality
and low resolution RTSP URLs for each camera, then install:

```bash
vmid=100
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/guests/${vmid}/frigate"
cp examples/guests/debian/frigate/secrets.env \
  "${home}/guests/${vmid}/frigate/secrets.env"
chmod 600 "${home}/guests/${vmid}/frigate/secrets.env"
```

```bash
FRIGATE_CAMERA_1_URL=rtsp://viewer:CHANGEME@cam1.example.test/stream
FRIGATE_CAMERA_1_SUB_URL=rtsp://viewer:CHANGEME@cam1.example.test/stream_sub
FRIGATE_CAMERA_2_URL=rtsp://viewer:CHANGEME@cam2.example.test/stream
FRIGATE_CAMERA_2_SUB_URL=rtsp://viewer:CHANGEME@cam2.example.test/stream_sub
```

Tracked `config.yaml` uses those env vars as-is. No path rewriting.
go2rtc pulls each stream once over TCP ffmpeg, then Frigate restreams from
go2rtc for detect, record, and live view. Recordings keep motion segments
for three days without audio. OpenVINO on CPU tracks people, cats, and dogs
at 5 FPS on the small substreams only, with contrast motion and score filters.

```bash
make deploy VMID=100 SERVICE=frigate
```

Install skips a guest file whose SHA-256 digest already matches the local file.
When the digest differs, install asks first on stderr; answer `y` or `yes` on
stdin to overwrite. `--force` overwrites without that prompt.

On first boot with no users, Frigate prints an admin password to the container
log. Read it with:

```bash
./scripts/bin/blue-zone.sh compose 100 logs frigate
```

Log in as `admin` with that password, then set your own under Settings > Users.
Tracked config keeps `auth.reset_admin_password: false` so later starts keep
your password. Set it true only to recover a lost password, reinstall, recreate
the container, read the new password from the log, then set it false again.

OpenVINO on CPU is practical with KVM and low resolution substreams, and it
is usually faster than the TFLite CPU detector. After live view works, draw
camera-specific motion masks and zones in the Frigate UI for trees, roads,
and sky so false detections and unnecessary inference drop further.

## Tailscale Serve for Frigate

Publish Frigate through the Tailscale LXC profile `frigate` service. See
[tailscale.md](tailscale.md).

## Compose commands

Install stages each selected service under `/opt/blue-zone/data/<name>/` on
the guest, with `docker-compose.yaml` next to that service's data and config.
On the guest, `~/blue-zone` symlinks to `/opt/blue-zone/data`, a shortcut into
that same tree for anyone who logs in directly. The `compose` command
creates, destroys, starts, stops, restarts, or tails one named service, or every
installed service, through the same SSH transport as other guest work.
`create` builds the container if missing then starts it; `destroy` removes
it; `start`, `stop`, and `restart` act on an existing container without
creating or removing it. `compose logs` needs a service name. Provisioned VMs
start with the Proxmox host, Docker starts with the guest, and services use
Compose restart policies.

Make targets route to the CLI for Docker Compose on Debian service guests:

```bash
make deploy VMID=100 SERVICE=frigate
make create VMID=100
make logs VMID=100 SERVICE=frigate
make stop VMID=100
make start VMID=100
make restart VMID=100 SERVICE=frigate
make destroy VMID=100
```

`create`, `destroy`, `start`, `stop`, `restart`, `logs`, and `deploy` require
`VMID=`. `logs` also requires `SERVICE=`, and `deploy` requires it on a Debian
guest. On a Debian guest, `make deploy` runs `install --force` and then
`compose create`, joined with `&&`, so compose runs only after install succeeds.
On an `lxc` guest, `make deploy` runs `guest <vmid> --force` instead.

On a Debian service guest, `make start`, `make stop`, and `make restart` only
act on Compose containers inside the guest, never on the Proxmox VM itself.
Make reads `type` from `config.json`, so the same targets against an `lxc`
guest control the container instead. See
[LXC power control](../guests.md#day-to-day-lxc-power-control).
