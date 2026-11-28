# torrent

GlueTun VPN + qBittorrent/Radarr/Sonarr/Lidarr/Jackett/Jellyseerr/FlareSolverr
as quadlets in one unprivileged LXC. Replaces the old VM in `../torrent-vm/`.

Everything except gluetun runs inside gluetun's netns
(`Net=container:gluetun`), so if the VPN is down nothing has network at all.
Ports are published on `gluetun.container` only. Traefik is its own quadlet in
`traefik/` (systemd, not part of the compose stack) on the LXC's host network,
routing by the file provider to `127.0.0.1:<port>` and serving the apps at
`*.torrent.homelan` - see `traefik/README.md`.

## create (on core)

```bash
sudo zfs create -o compression=zstd -o xattr=sa -o atime=off ssd/appdata/torrent
sudo zfs create -o quota=100G ssd/podman/torrent   # parent ssd/podman may need creating too

lxc profile create torrent
lxc profile edit torrent   # paste profile.yaml
lxc launch ubuntu:24.04 torrent -p default -p torrent
```
