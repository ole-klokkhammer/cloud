# torrent

GlueTun VPN + qBittorrent/Radarr/Sonarr/Lidarr/Jackett/Jellyseerr/FlareSolverr
as quadlets in one unprivileged LXC. Replaces the old VM in `../torrent-vm/`.

Everything except gluetun runs inside gluetun's netns
(`Net=container:gluetun`), so if the VPN is down nothing has network at all.
Ports are published on `gluetun.container` only. Traefik runs in the compose
stack with the docker provider pointed at podman's API socket
(`/run/podman/podman.sock` -> `/var/run/docker.sock`, needs
`systemctl enable --now podman.socket` in the LXC) and serves the apps at
`*.torrent.homelan` - see `quadlets/stack/TRAEFIK.md`.

## create (on core)

```bash
sudo zfs create -o compression=zstd -o xattr=sa -o atime=off ssd/appdata/torrent
sudo zfs create -o quota=100G ssd/podman/torrent   # parent ssd/podman may need creating too

lxc profile create torrent
lxc profile edit torrent   # paste profile.yaml
lxc launch ubuntu:24.04 torrent -p default -p torrent
```

## inside the instance

```bash
lxc exec torrent -- bash
```

1. Install podman — run `lxd/common/podman/podman-setup.sh` as-is
   (its storage.conf points graphroot at `/ssd/podman`, which this profile
   mounts from the `ssd/podman-torrent` dataset).
2. Copy configs from the old VM's zvol (run on core while the VM is stopped):

   ```bash
   sudo mount -o ro /dev/zvol/ssd/vm/torrent-zvol /mnt/tcopy
   sudo mkdir -p /ssd/appdata/torrent/config /ssd/appdata/torrent/traefik/dynamic
   sudo rsync -aHAX /mnt/tcopy/torrent/config/ /ssd/appdata/torrent/config/
   sudo chown -R root:root /ssd/appdata/torrent/config
   sudo umount /mnt/tcopy
   ```

3. On core: `mkdir /ssd/appdata/env/torrent` and copy the old
   `torrent-stack.env` → `/ssd/appdata/env/torrent/torrent.env`
   (only that subfolder of the env dataset is mounted into this box)

## deploy

```bash
make deploy      # from this folder
make status
make logs APP=radarr
```

## check it before trusting it

- pfSense: point the `torrent.homelan` override at the new LXC's IP
  (MAC is pinned: `00:16:3e:5c:a9:71`)
- core has wireguard loaded: `lsmod | grep wireguard`
- VPN works: `podman exec gluetun curl -s ifconfig.co` → VPN exit IP
- Kill switch: stop gluetun, qBittorrent should be *completely* unreachable

## notes

- `PUID/PGID=0` in the arr units is deliberate: the appdata mount is
  idmapped (`shift: true`), so configs are owned by container root.
- Media (`/hdd/media`, `/hdd/music`) is bound straight from core — the VM
  had to NFS it, the LXC doesn't.
- `lidarr-feeder` from the old stack is not migrated yet.
