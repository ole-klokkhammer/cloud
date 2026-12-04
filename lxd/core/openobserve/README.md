# OpenObserve (bare-metal) — core:openobserve

Logging/metrics/traces backend for the fleet: a single statically linked Rust
binary run under systemd inside its own LXC. No podman, no image: LXD does the
orchestration (profile, snapshots, restarts), the binary does the rest. See
[../../pods/README.md](../../pods/README.md) for the pods-vs-LXC reasoning.

## Layout

| on the instance                       | from                                   |
| ------------------------------------- | -------------------------------------- |
| `/usr/local/bin/openobserve`          | `make binary` (pinned `VERSION`)       |
| `/etc/systemd/system/openobserve.service` | `systemd/openobserve.service`      |
| `/ssd/appdata/env/openobserve.env`    | `config/env.example` (secrets, 600)    |
| `/ssd/ephemeral/openobserve/data`     | dataset mount (`ZO_DATA_DIR`)          |

## Bring-up

```bash
# first, on core: create the data dataset (see Disk below)
sudo zfs create -p -o compression=zstd -o atime=off -o xattr=sa -o acltype=posixacl \
  -o recordsize=1M -o quota=200G ssd/ephemeral/openobserve

make create                 # profile + lxc launch ubuntu:24.04 core:openobserve
make install                # openobserve user + data dirs
$EDITOR config/env.example  # root creds + retention BEFORE first start
make env                    # push env (refuses to overwrite an existing one)
make binary                 # download pinned version, push, verify
make deploy                 # unit, enable, restart, check :5080
make test                   # /healthz over the LAN address
```

Then browse `http://<instance-ip>:5080`, log in with the env-file credentials,
and point shippers (vector/fluent-bit/.promtail or plain `POST /api/default/_json`)
at it.

## Disk

Create the data dataset on **core** before `make create` — the profile bind-mounts
this path, and LXD will not create the source for you:

```bash
# WAL + parquet: bulk, deliberately NOT backed up (rebuildable telemetry)
# (-p creates the ssd/ephemeral parent; properties apply to the leaf only)
sudo zfs create -p -o compression=zstd -o atime=off -o xattr=sa -o acltype=posixacl \
  -o recordsize=1M -o quota=200G ssd/ephemeral/openobserve
```

Secrets/config need no dataset of their own: they live in the fleet-wide
`/ssd/appdata/env/openobserve.env` (same convention as llm, pods, torrent,
mediamtx), which the profile mounts in and sanoid already snapshots via
`ssd/appdata`. The fleet-wide policy: `ssd/appdata` holds irreplaceable state
and is snapshot/pruned by sanoid; `ssd/ephemeral` holds reproducible bulk data
and has no sanoid section at all. If recent telemetry ever becomes worth
protecting, add a `[ssd/ephemeral/openobserve]` section to sanoid.conf with
`weekly = 1` rather than moving the data back.

- `compression=zstd` — the payload is logs and Parquet columns; zstd squeezes text
  considerably better than lz4 and compaction reads are sequential enough that the
  extra CPU is a non-issue. (Use `lz4` if this box ever feels the crunch.)
- `recordsize=1M` — WAL Arrow files and compacted Parquet files are large and read
  back in big sequential runs; small records would only add fragmentation.
- `xattr=sa` + `acltype=posixacl` — required for the profile's `shift: "true"`
  idmapped mount to work cleanly.
- `quota=200G` on the data dataset — soft capacity brake: OpenObserve happily
  ingests until the pool is full, and a dataset quota fails ingestion with a
  clear error instead of taking down the rest of `ssd`. Size it to what you can
  spare; retention is still the real brake (see Ops notes).

## Ops notes

- **Capacity:** retention (`ZO_COMPACT_*`, stream `retention_hours` in the UI)
  is the disk brake — set it early, the defaults keep everything forever.
- **Memory:** the profile caps at 8 GB; heavy queries hitting the cap is the
  first thing to look at if the service gets OOM-killed (`journalctl -u openobserve`).
- **Upgrades:** bump `VERSION` in the Makefile, `make binary deploy`. The old
  binary is kept as `openobserve.prev` for a quick rollback. Data is forward-only:
  snapshot before jumping minor versions (`lxc snapshot core:openobserve pre-<ver>`).
- **Backups:** the env file at `/ssd/appdata/env/openobserve.env` is covered by
  sanoid's recursive snapshots of `ssd/appdata` (daily x7 + weekly x2). The
  `data/` dir under `ssd/ephemeral` is intentionally not backed up — losing it
  costs recent telemetry, which the shippers regenerate, and the root user is
  recreated from the env file on next boot. If that ever stops being acceptable,
  add a weekly sanoid section for `ssd/ephemeral/openobserve` (see Disk).
