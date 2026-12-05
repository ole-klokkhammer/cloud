# openobserve — fleet observability sink (hub0)

One OpenObserve box on `hub0` (the second fault domain) for logs + metrics + alerts
across the fleet. Implements the off-host monitoring decision from
`../../../drafts/edge-node/README.md` and the durable journal plane from
`../../../drafts/logging/README.md`.

**Golden rule:** producers live everywhere, the observer lives only here. Nothing
observability-related runs on `core` except agents that push out and buffer locally —
if the observer shared `core`, then `core` panics = no logs, no metrics, no alerts,
exactly when you want all three.

## architecture

```mermaid
flowchart TB
  subgraph core ["core — RTX 5090 (subject, never observer)"]
    A1["otelcol per LXC<br/>journald + hostmetrics<br/>persistent send queue"]
    VA["vmagent<br/>scrapes dcgm-exporter + infernix /metrics<br/>disk-buffered remote_write"]
    K3S["k3s: kube-prometheus-stack<br/>remote_write only"]
    MM["Mattermost / Zulip<br/>(alert viewers, ON core)"]
  end
  subgraph hub0 ["hub0 (this box)"]
    A3["otelcol per LXC (same template)"]
    O2["OpenObserve :5080"]
    JR["journal-remote :19532<br/>durable .journal files"]
    BB["blackbox_exporter :9115<br/>probes llm.linole.org, Traefik,<br/>MQTT 1883, cert expiry"]
  end
  nucs["pfSense NUC / UPS / switch"]
  PHONE(["phone — Telegram/email for CRITICAL"])

  A1 -- OTLP --> O2
  A3 -- OTLP --> O2
  VA -- "remote_write → /api/default/prometheus/api/v1/write" --> O2
  K3S -- remote_write --> O2
  JUP["systemd-journal-upload per instance"] -- "push, resumes from cursor" --> JR
  BB -. probes .-> core
  BB -. snmp .-> nucs
  O2 --> MM
  O2 -- critical --> PHONE
```

Four planes:

| Plane | Component | Why it exists |
|---|---|---|
| Query/search | OpenObserve | grep, dashboards, trends, alert rules (SQL) |
| Durable truth | journal-remote sink | `journalctl -D /var/log/journal/remote -u mosquitto` works when everything fancy is down |
| Uptime | blackbox_exporter | "is it up" answered independently of every producer |
| Alert delivery | O2 rules → Mattermost (casual) + Telegram/email (critical) | Mattermost lives on `core`, so "core is the incident" must reach the phone out-of-band |

Agents keep local buffers (otelcol persistent queue, journal-upload `--save-state`
cursor): a down `hub0` loses nothing; producers resume when it returns.

Traces: deliberately absent — discrete services, no service mesh to trace.

## setup (inside the LXC unless noted)

`Makefile` here is the maintained deploy path (`make help` lists the targets); the
snippets below are what each one does and why. Two places where the Makefile and these
notes differ, both worth a look: the Makefile installs the quadlets rootful under
`/etc/containers/systemd` (managed as `systemctl ... container.openobserve.service`,
like `core:pods` and `core:llm`) instead of `~/.config/containers/systemd`, and it
points journal-remote at `/opt/logs/remote` - the `logs` LV from `profile.yaml` - rather
than the packaged `/var/log/journal/remote`, which would leave that LV unused.


### storage — on the hub0 HOST

```bash
sudo lvcreate -L 20G -n openobserve ubuntu-vg && sudo mkfs.btrfs /dev/ubuntu-vg/openobserve
sudo mkdir -p /opt/openobserve/data
sudo lvcreate -L 10G -n logs ubuntu-vg && sudo mkfs.btrfs /dev/ubuntu-vg/logs
sudo mkdir -p /opt/logs/remote
```

btrfs gives snapshots before O2 version bumps; 20 G with Ziox compression lasts a
long time at fleet scale. Host also: cap ZFS/ARC-equivalent pressure and remember
`hub0` hosts dev/CI — see RAM budget below.

### lxc

```bash
lxc profile create openobserve
lxc profile edit openobserve   # contents: profile.yaml
lxc launch ubuntu:24.04 openobserve -p default -p openobserve
lxc exec openobserve -- bash
```

### openobserve (quadlet)

Copy `quadlets/openobserve/container.openobserve.container` +
`container.openobserve.env` (chmod 600, set the password) into
`~/.config/containers/systemd/` inside the container, then:

```bash
systemctl --user daemon-reload
systemctl --user start openobserve
```

UI/API: `http://logs.hub0.homelan:5080`, org `default`, root = `root@default`.
Set per-stream retention in the UI (e.g. 365 d for `fleet-logs`).

### journal-remote sink

Durable plane — real `.journal` files, `journalctl -D` filters keep working across
hosts. Verified end-to-end in `drafts/logging/README.md`.

```bash
sudo apt install -y systemd-journal-remote
sudo systemctl edit systemd-journal-remote   # ExecStart= then:
# ExecStart=/lib/systemd/systemd-journal-remote \
#   --listen-http=0.0.0.0:19532 --output=/var/log/journal/remote/ --split-mode=host
sudo systemctl enable --now systemd-journal-remote
```

`/var/log/journal/remote` is the `logs` LV from the profile (`/opt/logs/remote`).

### blackbox_exporter

Second quadlet beside O2 (`prom/blackbox-exporter`). Probes: `http_2xx` on
llm.linole.org + Traefik-fronted services, `tcp_connect` on MQTT 1883,
`file:cert_expiry` on the auto.crt pairs, `snmp` for the pfSense NUC/UPS. Scrape
blackbox with a small Prometheus (or vmagent) in the same container, remote_writing
into O2 — keep the whole probe loop on `hub0` so probe history survives `core`
being offline. O2 has no synthetic checks; this component is mandatory.

## producers (every LXC/host)

**Preferred: one quadlet per LXC.** Every workload LXC already runs podman, so the
agent itself is a quadlet — [quadlets/otelcol/container.otelcol.container](quadlets/otelcol/container.otelcol.container)
plus this config at `/etc/otel-agent/otelcol.yaml` in that LXC. No installer, no
apt state, rollback is `podman rm`. (For the rare LXC/host **without** podman: run
the official OpenObserve OTel installer script for the binary + unit and drop the
same config onto it — but their Linux examples default to `filelog` on
`/var/log/*.log`, which is wrong for LXCs where quadlet stdout lives in the
journal, so the config always comes from this repo.)

Then hard-cap whichever unit the quadlet/installer produces:

```ini
[Service]
CPUQuota=5%
MemoryMax=150M
```

Per-instance gotchas the installer will NOT do:

1. **Persistent journal or nothing ships:**
   `mkdir -p /var/log/journal && sed -i 's/^#\?Storage=.*/Storage=persistent/' /etc/systemd/journald.conf`
   → `systemctl restart systemd-journald && journalctl --flush`
2. Second unit for the durable plane:
   `systemd-journal-upload --url=http://logs.hub0.homelan:19532 --save-state`
3. Distinct `host.name` per instance (`core:mqtt`, `hub0:zigbee`, `core`, …).

Canary one LXC first, verify both logs and hostmetrics arrive with correct
`host.name`, then freeze into a loop:

```bash
for i in core:mqtt core:ha hub0:zigbee; do
  lxc file push config/otelcol.yaml "$i"/etc/otel-agent/otelcol.yaml
  lxc file push quadlets/otelcol/container.otelcol.container \
      "$i"/home/ole/.config/containers/systemd/container.otelcol.container
  lxc exec "$i" -- systemctl --user daemon-reload
done
```

### core specifically

- `dcgm-exporter` quadlet on the 5090 (temp/power/VRAM/util)
- keep scraping Infernix `/metrics` — the `infernix_*` gauges `drafts/llm-perf/`
  reads manually today become dashboards
- both scraped by a `vmagent` quadlet on `core` with `--remoteWrite.tmpDataPath`
  (disk buffer) → O2's `/api/default/prometheus/api/v1/write`
- k3s: kube-prometheus-stack with `remoteWrite` → the same O2 endpoint; drop local
  Prometheus retention so history lives only on `hub0`

## alerts

O2 alert rules → Mattermost for everything, **critical** additionally via
Telegram/email (out-of-band — viewers on `core` can't show you `core` is down):

| rule | severity |
|---|---|
| blackbox probe failing (llm, traefik, mqtt, cert < 14 d) | critical |
| `core` unreachable / hostmetrics stale | critical |
| fs > 85 % · SMART predictive-fail · oom-kill counter incremented | critical |
| unit/container restart-looping (journal pattern) | warning |
| GPU > 85 °C sustained / power-limit hit while serving | warning |

## ops

- snapshot the `openobserve` LV before every O2 upgrade; pin the tag, upgrades are
  deliberate
- export dashboards + alert rules to `export/` here periodically — `hub0` stays
  disposable in the spirit of "no sole copy of anything irreproducible"
- retention lives in O2 stream settings, not in LV deletion
- escape hatch: if O2 search/alerting disappoints, the agents don't change —
  repoint otelcol at VictoriaLogs/VictoriaMetrics, keep this box as the sink

## build order

- [ ] 1. hub0: LVs, profile, LXC, O2 + journal-remote + blackbox up
- [ ] 2. canary LXC: O2 otel script + repo config, persistent journal
- [ ] 3. fleet rollout, `host.name` verified per instance
- [ ] 4. blackbox probes + alert rules → Mattermost + Telegram
- [ ] 5. core: dcgm + vmagent (+ Infernix scrape), then k3s remote_write
- [ ] 6. dashboards (fleet overview, GPU/llm, uptime) exported to `export/`
