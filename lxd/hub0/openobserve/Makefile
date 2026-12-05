# OpenObserve sink on its own LXC: hub0:openobserve - logs + metrics + alerts for the
# whole fleet. hub0 is the second fault domain on purpose: the observer has to survive
# core being the incident (README.md has the reasoning and the build order).
#
# Three pieces, one box:
#   openobserve     quadlet, openobserve/ziox, :5080  -> /opt/openobserve/data (20G LV)
#   journal-remote  deb, :19532                        -> /opt/logs/remote      (10G LV)
#   otel-agent      quadlet pushed OUT to the other LXCs (quadlets/otelcol/)
#
# A fresh box, in order:
#   make host-prep CONFIRM=yes   hub0 host: the two LVs, btrfs, fstab, mounts
#   make profile                 apply profile.yaml
#   make launch                  lxc launch ubuntu:24.04 openobserve -p default -p openobserve
#   make install                 podman + systemd-journal-remote + curl, auto-update timer
#   make env                     drop in the env file, set ZO_ROOT_USER_PASSWORD (first boot!)
#   make deploy                  push all of it, daemon-reload, restart, check
#   make producer TARGET=core:mqtt    canary one LXC, then make producers
#
# blackbox_exporter (the uptime plane in README.md) still has no quadlet here - the two
# services above are what this folder owns.
#
# Day to day:
#   make check | status | logs | ps | smoke | read | sink-selftest | diff
#   make snapshot | upgrade      LV snapshot before every O2 version bump
#
# Two quadlet facts this file leans on (podman-systemd.unit(5)): the generated unit is
# named after the file, so container.openobserve.container is managed as
# `systemctl ... container.openobserve.service`; and a relative EnvironmentFile= is
# resolved next to the quadlet file, so the quadlet and its env file stay together in
# /etc/containers/systemd under their repo names. Rootful (/etc), like core:pods and
# core:llm - the data and journal LVs are root-owned, and the profile sets nesting=yes.
#
# Run where the `lxc` CLI is configured for the `hub0:` remote. Off-host:
#   make LXC_BIN='ssh hub0 sudo lxc' deploy
#   make HOST_BIN='ssh hub0 sudo' host-prep

LXC      := hub0:openobserve
LXC_BIN  ?= lxc
HOST_BIN ?= ssh hub0 sudo

# the remote part of $(LXC), for the profile and the launch
REMOTE    := $(word 1,$(subst :, ,$(LXC)))
PROFILE   := openobserve
BASE_IMG  := ubuntu:24.04

QUADLET_DIR := /etc/containers/systemd
QUADLET_SRC := quadlets/openobserve/container.openobserve.container
ENV_SRC     := quadlets/openobserve/container.openobserve.env.example
# deployed under the repo names: the quadlet and its env file must sit side by side
QUADLET     := $(notdir $(QUADLET_SRC))
ENVFILE     := container.openobserve.env
# the podman generator names the unit after the file
UNIT_NAME   := $(basename $(QUADLET))
# podman name, from ContainerName= in the quadlet
CNAME       := openobserve
# read from the quadlet so the tag lives in exactly one place
IMAGE       := $(shell sed -n 's/^Image=//p' $(QUADLET_SRC) 2>/dev/null)
PORT        := 5080
ORG         := default
DATA_DIR    := /opt/openobserve/data
SMOKE       := make-smoke

JRN          := systemd-journal-remote
JRN_SOCK     := systemd-journal-remote.socket
JRN_CONF_DIR := /etc/systemd/journal-remote.conf.d
JRN_PORT     := 19532
JRN_OUT      := /opt/logs/remote

VG        := ubuntu-vg
LV_DATA   := /dev/$(VG)/openobserve
LV_LOGS   := /dev/$(VG)/logs
DATA_SIZE ?= 20G
LOGS_SIZE ?= 10G
SNAP_SIZE ?= 5G

OTEL_SRC   := quadlets/otelcol/container.otelcol.container
OTEL       := $(basename $(notdir $(OTEL_SRC)))
OTEL_CONF  := /etc/otel-agent/otelcol.yaml
PRODUCERS  ?= core:mqtt core:ha hub0:zigbee
N          ?= 100

# repo file : path it lives at on the box
DIFF_PAIRS := $(QUADLET_SRC):$(QUADLET_DIR)/$(QUADLET) \
              config/journal-remote.conf:$(JRN_CONF_DIR)/10-fleet.conf \
              systemd/journal-remote-fleet.conf:/etc/systemd/system/$(JRN).service.d/fleet.conf

.PHONY: help host-prep profile launch install env quadlet sink mounts deploy \
        start stop restart status logs ps check smoke read sink-selftest diff \
        producer producers snapshot upgrade

help: ## list the targets
	@grep -hE '^[a-zA-Z0-9_.-]+:.*##' $(MAKEFILE_LIST) \
	  | awk -F':.*## ' '{printf "  \033[36m%-13s\033[0m %s\n", $$1, $$2}'

# ------------------------------------------------------------------- provisioning

host-prep: ## hub0 host, one-time: LVs + btrfs + fstab (needs CONFIRM=yes)
	@test "$(CONFIRM)" = "yes" || { \
	  echo "creates $(LV_DATA) and $(LV_LOGS) in $(VG), mkfs.btrfs on any that has no"; \
	  echo "filesystem yet, and adds both to /etc/fstab. Nothing is overwritten, but"; \
	  echo "this touches the hub0 host - re-run with CONFIRM=yes"; exit 1; }
	@$(HOST_BIN) 'set -e; \
	  for d in $(LV_DATA):$(DATA_DIR):$(DATA_SIZE) $(LV_LOGS):$(JRN_OUT):$(LOGS_SIZE); do \
	    lv=$${d%%:*}; rest=$${d#*:}; mnt=$${rest%%:*}; size=$${rest##*:}; \
	    test -b $$lv || lvcreate -L $$size -n $${lv##*/} $(VG); \
	    blkid $$lv >/dev/null 2>&1 || mkfs.btrfs $$lv; \
	    mkdir -p $$mnt; \
	    grep -q "[[:space:]]$$mnt[[:space:]]" /etc/fstab || \
	      echo "UUID=$$(blkid -s UUID -o value $$lv) $$mnt btrfs defaults,compress=zstd 0 2" >> /etc/fstab; \
	    mountpoint -q $$mnt || mount $$mnt; \
	    printf "  %-24s %s\n" $$mnt "$$(df -hP $$mnt | tail -n 1)"; \
	  done'

profile: ## apply profile.yaml on the instance's remote (creates it if missing)
	@$(LXC_BIN) profile show $(REMOTE):$(PROFILE) --project default >/dev/null 2>&1 || \
	  $(LXC_BIN) profile create $(REMOTE):$(PROFILE) --project default
	$(LXC_BIN) profile edit $(REMOTE):$(PROFILE) --project default < profile.yaml
	@$(LXC_BIN) profile show $(REMOTE):$(PROFILE) --project default

launch: ## create + start the instance from the profile (idempotent)
	@$(LXC_BIN) info $(LXC) --project default >/dev/null 2>&1 || \
	  $(LXC_BIN) launch $(BASE_IMG) $(LXC) --project default -p default -p $(PROFILE)
	@$(LXC_BIN) start $(LXC) --project default 2>/dev/null || true
	@$(LXC_BIN) info $(LXC) --project default | sed -n '1,14p'

install: ## in the instance: podman, the journald sink, curl, auto-update timer
	$(LXC_BIN) exec $(LXC) -- sh -c \
	  'DEBIAN_FRONTEND=noninteractive apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y podman $(JRN) curl'
	$(LXC_BIN) exec $(LXC) -- mkdir -p $(QUADLET_DIR)
	$(LXC_BIN) exec $(LXC) -- systemctl enable --now podman-auto-update.timer
	@echo "next: make env, edit the password on the box, then make deploy"

env: ## drop the O2 env file in from the example (chmod 600, never overwrites)
	$(LXC_BIN) exec $(LXC) -- sh -c \
	  'test -f $(QUADLET_DIR)/$(ENVFILE) || cat > $(QUADLET_DIR)/$(ENVFILE); chmod 600 $(QUADLET_DIR)/$(ENVFILE)' \
	  < $(ENV_SRC)
	@$(LXC_BIN) exec $(LXC) -- sh -c \
	  'if grep -q CHANGE_ME $(QUADLET_DIR)/$(ENVFILE); then \
	     echo "EDIT ME: ZO_ROOT_USER_PASSWORD is still CHANGE_ME - it is only read on the"; \
	     echo "  very first boot, so set it before the first start:"; \
	     echo "  $(LXC_BIN) exec $(LXC) -- \$${EDITOR:-vi} $(QUADLET_DIR)/$(ENVFILE)"; \
	   else echo "$(ENVFILE) in place"; fi'

quadlet: ## push the openobserve quadlet (no restart)
	$(LXC_BIN) file push $(QUADLET_SRC) $(LXC)$(QUADLET_DIR)/$(QUADLET)
	$(LXC_BIN) exec $(LXC) -- test -s $(QUADLET_DIR)/$(QUADLET)

sink: ## push the journal-remote config + ExecStart drop-in, keep the socket off
	$(LXC_BIN) exec $(LXC) -- mkdir -p $(JRN_CONF_DIR) $(JRN_OUT) /etc/systemd/system/$(JRN).service.d
	$(LXC_BIN) file push config/journal-remote.conf $(LXC)$(JRN_CONF_DIR)/10-fleet.conf
	$(LXC_BIN) file push systemd/journal-remote-fleet.conf $(LXC)/etc/systemd/system/$(JRN).service.d/fleet.conf
	# the unit runs as User=systemd-journal-remote and must own its output directory
	$(LXC_BIN) exec $(LXC) -- sh -c 'chown systemd-journal-remote:systemd-journal $(JRN_OUT) 2>/dev/null || true'
	# the packaged socket would grab :19532 and hand over an fd this ExecStart no
	# longer asks for, so the sink is a plain service, not socket-activated
	$(LXC_BIN) exec $(LXC) -- systemctl disable --now $(JRN_SOCK) 2>/dev/null || true
	$(LXC_BIN) exec $(LXC) -- systemctl daemon-reload
	$(LXC_BIN) exec $(LXC) -- systemctl enable $(JRN)

mounts: ## both LVs mounted? (O2 writing to the rootfs is the failure this catches)
	@$(LXC_BIN) exec $(LXC) -- sh -c '\
	  rc=0; \
	  for m in $(DATA_DIR) $(JRN_OUT); do \
	    if mountpoint -q $$m; then echo "  mounted      $$m"; \
	    else echo "  NOT MOUNTED  $$m - the LV from profile.yaml is missing; run make host-prep on hub0" >&2; rc=1; fi; \
	  done; exit $$rc'

deploy: quadlet sink ## push everything, daemon-reload, restart both planes, check
	@$(LXC_BIN) exec $(LXC) -- sh -c '\
	  f=$(QUADLET_DIR)/$(ENVFILE); \
	  test -f $$f || { echo "no $$f - run make env first" >&2; exit 1; }; \
	  grep -q CHANGE_ME $$f || exit 0; \
	  echo "$$f still has CHANGE_ME - ZO_ROOT_USER_PASSWORD is only read on the first boot" >&2; exit 1'
	@$(MAKE) --no-print-directory mounts
	$(LXC_BIN) exec $(LXC) -- systemctl daemon-reload
	$(LXC_BIN) exec $(LXC) -- systemctl restart $(UNIT_NAME) $(JRN)
	@$(MAKE) --no-print-directory check

# --------------------------------------------------------------- life management

start: ## systemctl start both planes
	$(LXC_BIN) exec $(LXC) -- systemctl start $(UNIT_NAME) $(JRN)

stop: ## systemctl stop both planes (data stays on the LVs)
	$(LXC_BIN) exec $(LXC) -- systemctl stop $(UNIT_NAME) $(JRN)

restart: ## restart OpenObserve only
	$(LXC_BIN) exec $(LXC) -- systemctl restart $(UNIT_NAME)
	@$(MAKE) --no-print-directory check

status: ## unit state for both planes + the container
	$(LXC_BIN) exec $(LXC) -- systemctl status $(UNIT_NAME) $(JRN) --no-pager
	$(LXC_BIN) exec $(LXC) -- podman ps -a --filter name=$(CNAME)

logs: ## last 100 journal lines of the container (make logs N=500 for more)
	$(LXC_BIN) exec $(LXC) -- journalctl -u $(UNIT_NAME) -n $(N) --no-pager

ps: ## what podman sees on the box
	$(LXC_BIN) exec $(LXC) -- podman ps -a
	$(LXC_BIN) exec $(LXC) -- sh -c \
	  'podman images | grep -i openobserve || echo "no openobserve image pulled yet - make upgrade"'

# ----------------------------------------------------------------------- checking

check: ## units, mounts, listeners, /healthz, streams, space on the LVs
	@$(LXC_BIN) exec $(LXC) -- sh -c '\
	  printf "%-14s %s\n" openobserve    "$$(systemctl is-active $(UNIT_NAME))" ; \
	  printf "%-14s %s\n" journal-remote "$$(systemctl is-active $(JRN))" ; \
	  printf "%-14s %s\n" image          "$$(podman inspect -f "{{.Config.Image}}" $(CNAME) 2>/dev/null) $(IMAGE)"; \
	  for p in $(PORT) $(JRN_PORT); do \
	    if ss -ltn | grep -q ":$$p "; then echo "port           $$p listening"; \
	    else echo "port           $$p NOT LISTENING"; fi; \
	  done; \
	  printf "%-14s " healthz; \
	  curl -fsS http://127.0.0.1:$(PORT)/healthz >/dev/null && echo ok || echo FAIL; \
	  if [ -f $(QUADLET_DIR)/$(ENVFILE) ]; then \
	    . $(QUADLET_DIR)/$(ENVFILE); \
	    printf "%-14s " streams; \
	    curl -fsS -u "$$ZO_ROOT_USER:$$ZO_ROOT_USER_PASSWORD" \
	      http://127.0.0.1:$(PORT)/api/$(ORG)/streams | head -c 300; echo; \
	  fi; \
	  df -hP $(DATA_DIR) $(JRN_OUT) | sed "s/^/  /"'

smoke: ## one document in through the JSON API: proves auth + the write path
	@$(LXC_BIN) exec $(LXC) -- sh -c '\
	  . $(QUADLET_DIR)/$(ENVFILE); \
	  now=$$(date +%s)000000; \
	  curl -fsS -u "$$ZO_ROOT_USER:$$ZO_ROOT_USER_PASSWORD" \
	    -H "Content-Type: application/json" \
	    -d "[{\"_timestamp\":$$now,\"msg\":\"make smoke $$(date -Is)\"}]" \
	    http://127.0.0.1:$(PORT)/api/$(ORG)/$(SMOKE)/_json; echo; \
	  echo "check it in the UI: http://logs.hub0.homelan:$(PORT)/web/  (org $(ORG), stream $(SMOKE))"'

read: ## the durable plane: journalctl over everything the instances shipped
	$(LXC_BIN) exec $(LXC) -- journalctl --no-pager -D $(JRN_OUT) \
	  $(if $(HOST),_HOSTNAME=$(HOST),) $(if $(UNIT),-u $(UNIT),) --since "$(or $(SINCE),-1h)"

sink-selftest: ## send one line through journal-remote and read it back out of the LV
	$(LXC_BIN) exec $(LXC) -- sh -c \
	  'echo "sink selftest at $$(date -Is)" | systemd-cat --identifier=sink-selftest'
	sleep 2
	$(LXC_BIN) exec $(LXC) -- journalctl --no-pager -D $(JRN_OUT) -t sink-selftest -n 3
	@$(LXC_BIN) exec $(LXC) -- sh -c 'ls -1 $(JRN_OUT) | sed "s/^/  /"'

diff: ## repo vs what is deployed (catches someone editing on the box)
	@for pair in $(DIFF_PAIRS); do \
	  src=$${pair%%:*}; dst=$${pair##*:}; out=/tmp/running.$${src##*/}; \
	  if $(LXC_BIN) file pull $(LXC)$$dst $$out 2>/dev/null; then \
	    diff -u $$src $$out && echo "  $$src in sync" \
	      || echo "^ $$src drift - make deploy pushes the repo copy"; \
	  else echo "  $$src not deployed on $(LXC)"; fi; \
	done

# --------------------------------------------------------------------- producers

producer: ## one producer LXC: make producer TARGET=core:mqtt [NAME=core:mqtt]
	@test -n "$(TARGET)" || { echo "usage: make producer TARGET=core:mqtt [NAME=<host.name>]" >&2; exit 1; }
	@$(LXC_BIN) exec $(TARGET) -- sh -c 'command -v podman >/dev/null' || \
	  { echo "podman missing on $(TARGET) - run: make -C ../../common/podman LXC=$(TARGET) setup" >&2; exit 1; }
	$(LXC_BIN) exec $(TARGET) -- sh -c 'mkdir -p $$(dirname $(OTEL_CONF)) $(QUADLET_DIR) /var/log/journal'
	$(LXC_BIN) file push config/otelcol.yaml $(TARGET)$(OTEL_CONF)
	$(LXC_BIN) file push $(OTEL_SRC) $(TARGET)$(QUADLET_DIR)/$(notdir $(OTEL_SRC))
	# the value line under "- key: host.name" - rewritten, so re-running with a new
	# NAME actually changes it instead of leaving REPLACE_ME or the previous name
	$(LXC_BIN) exec $(TARGET) -- sed -i '/key: host.name/{n;s|.*|        value: "$(or $(NAME),$(TARGET))"|;}' $(OTEL_CONF)
	$(LXC_BIN) exec $(TARGET) -- grep -A1 "key: host.name" $(OTEL_CONF)
	# volatile journal = nothing to ship after a reboot; --flush moves it and switches mode
	$(LXC_BIN) exec $(TARGET) -- sh -c 'systemd-tmpfiles --create --prefix /var/log/journal; journalctl --flush || true'
	$(LXC_BIN) exec $(TARGET) -- systemctl daemon-reload
	$(LXC_BIN) exec $(TARGET) -- systemctl restart $(OTEL)
	@echo "--- $(TARGET): want active, and host.name=$(or $(NAME),$(TARGET)) in the O2 UI ---"
	$(LXC_BIN) exec $(TARGET) -- systemctl is-active $(OTEL)

producers: ## ship otel-agent to every LXC in the PRODUCERS list
	@for t in $(PRODUCERS); do \
	  echo "== $$t"; \
	  $(MAKE) --no-print-directory producer TARGET=$$t NAME=$$t || exit 1; \
	done

# ------------------------------------------------------------------------ upgrades

snapshot: ## snapshot the data LV - do this before every O2 version bump
	@$(HOST_BIN) 'set -e; s=openobserve-$$(date +%Y%m%d-%H%M%S); \
	  lvcreate -L $(SNAP_SIZE) -s -n $$s $(LV_DATA); lvs $(VG)/$$s'
	@echo "drop it once the new version is happy: lvremove -f $(VG)/<name>"

upgrade: ## snapshot, re-pull the image the quadlet names, restart (SKIP_SNAPSHOT=yes)
	@test "$(SKIP_SNAPSHOT)" = "yes" || $(MAKE) --no-print-directory snapshot
	$(LXC_BIN) exec $(LXC) -- podman pull $(IMAGE)
	$(LXC_BIN) exec $(LXC) -- systemctl restart $(UNIT_NAME)
	@$(MAKE) --no-print-directory check
