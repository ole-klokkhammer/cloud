# traefik

traefik is a quadlet (`traefik.container` → systemd unit `traefik.service`) in the
`core:torrent` LXC. It used to be a service in `../torrent-stack/compose.yaml` and
was moved out so systemd, not compose, owns it: it now survives `make down` on the
stack and is restarted independently of gluetun.

it runs on the LXC's **host** network. the apps share gluetun's netns and publish
their ports there, so every backend is `http://127.0.0.1:<port>` as far as traefik
is concerned - on a bridge network those backends would be unreachable.

routing is the **file provider** only: `dynamic/*.yaml` is bind-mounted to
`/etc/traefik/dynamic` and `--providers.file.watch=true` hot-reloads it. there is
no docker provider and no `podman.socket` mount, so `Label=traefik.*` on a
container does nothing here - put routes in `dynamic/routes.yaml` instead.

## urls

| url | service | backend |
| --- | --- | --- |
| http://qbittorrent.torrent.homelan | qbittorrent | 127.0.0.1:8080 |
| http://radarr.torrent.homelan | radarr | 127.0.0.1:7878 |
| http://sonarr.torrent.homelan | sonarr | 127.0.0.1:8989 |
| http://lidarr.torrent.homelan | lidarr | 127.0.0.1:8686 |
| http://jackett.torrent.homelan | jackett | 127.0.0.1:9117 |
| http://jellyseerr.torrent.homelan | jellyseerr | 127.0.0.1:5055 |
| http://dashboard.torrent.homelan | traefik dashboard | 127.0.0.1:8081 |

notes:
- plain http, lan only - `.homelan` is not public, so no letsencrypt.
  (add a self-signed cert + 443 entrypoint later if you want tls, cf. auto.crt)
- the dashboard is also listening raw on :8081 (`--api.insecure`); the router
  above is just a name for it. :8081 rather than :8080 because the gluetun
  published qbittorrent webui port already holds :8080 on this box.
- flaresolverr is intentionally not proxied - the *arrs talk to it directly
  inside the shared gluetun netns.
- the `traefik.http.*` labels in `../lidarr-feeder/lidarr-feeder.container` are
  inert (no container provider is enabled); add a router for it in
  `dynamic/routes.yaml` once its port is known.

## deploy

from this folder (run on core):

    make deploy    # quadlet + routes, daemon-reload, enable, restart
    make sync      # routes only - the file provider normally picks them up live
    make status
    make logs

first deploy after the move off compose, drop the container the old compose
service left behind or it keeps holding :80/:443:

    make remove-compose-container

the dynamic dir is under the appdata dataset the profile binds into the box, so
routes survive a rebuild; create it once on core if you prefer to seed it there:

    sudo zfs create -o compression=zstd -o atime=off -o xattr=sa ssd/appdata/torrent/traefik

## pfsense dns (unbound custom options)

services - dns-resolver - custom options. `redirect` + a single apex record is
enough: it makes unbound answer any name under the zone with that record, so all
the `*.torrent.homelan` web uis resolve without per-host entries - same form the
core-cloud block uses:

local-zone: "torrent.homelan." redirect
local-data: "torrent.homelan. A 192.168.10.146"

(ip = the torrent LXC's address; match it to whatever the box actually has)
