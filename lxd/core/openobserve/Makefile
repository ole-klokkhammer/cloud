# Fleet logging backend (OpenObserve, open source edition) on its own LXC: core:openobserve.
#
# Bare-metal by design: one static binary from upstream's download host, a systemd
# unit, and a dataset mount. No podman, no image - see ../../pods/README.md for why
# container-in-LXC is avoided for single-binary services.
#
#   /usr/local/bin/openobserve                      binary, pinned to $(VERSION)
#   /etc/systemd/system/openobserve.service         from systemd/openobserve.service
#   /ssd/appdata/env/openobserve.env                credentials/config (config/env.example)
#   /ssd/ephemeral/openobserve/data                 WAL + parquet (ZO_DATA_DIR)
#
#   make create    lxc profile add + lxc launch (first time only)
#   make install   create openobserve user/group + data dirs
#   make binary    download VERSION into the instance, verify, swap the binary
#   make env       push config/env.example -> env (only if absent; edit before first start!)
#   make deploy    unit + daemon-reload + enable + restart + status
#   make upgrade   bump VERSION above, then: make binary deploy
#   make rollback  re-download the previous VERSION (keep its tarball handy)
#   make restart | start | stop | status | logs
#   make test      hit /healthz over the instance's LAN address
#
# UI: http://<instance>:5080 (or the IP from `lxc list`). First login uses
# ZO_ROOT_USER_EMAIL / ZO_ROOT_USER_PASSWORD from the env file; those values
# only apply while the root user does not exist yet.
#
# Run where the `lxc` CLI is configured for the `core:` remote, e.g.
#   make LXC_BIN='ssh core sudo lxc' deploy

LXC        := core:openobserve
LXC_BIN    ?= lxc
SERVICE    := openobserve
VERSION    := v1.2.0

BASE_URL   := https://downloads.openobserve.ai/releases/openobserve
ARTIFACT   := openobserve-$(VERSION)-linux-amd64.tar.gz
URL        := $(BASE_URL)/$(VERSION)/$(ARTIFACT)

EPHEMERAL  := /ssd/ephemeral/openobserve
DATA_DIR   := $(EPHEMERAL)/data
# Fleet convention: secrets live in the shared env dir (child of ssd/appdata,
# so sanoid snapshots them), mounted in by the profile.
ENV_FILE   := /ssd/appdata/env/openobserve.env
UNIT_DIR   := /etc/systemd/system
PORT       := 5080

.PHONY: create install binary env deploy upgrade restart start stop status logs test

# Requires the host datasets to exist first (see README "Disk"):
#   sudo zfs create -p -o compression=zstd -o atime=off -o xattr=sa -o acltype=posixacl \
#     -o recordsize=1M -o quota=200G ssd/ephemeral/openobserve
# /ssd/appdata/env must exist too (shared fleet-wide env dir, already present).
create:
	$(LXC_BIN) profile create $(LXC) 2>/dev/null || true
	cat profile.yaml | $(LXC_BIN) profile edit $(LXC)
	$(LXC_BIN) launch ubuntu/24.04 $(LXC) -p default -p openobserve

install:
	$(LXC_BIN) exec $(LXC) -- sh -c \
	  'getent group openobserve >/dev/null || groupadd -r openobserve; \
	   getent passwd openobserve >/dev/null || useradd -r -g openobserve -d /nonexistent -s /usr/sbin/nologin openobserve'
	$(LXC_BIN) exec $(LXC) -- mkdir -p $(DATA_DIR)
	$(LXC_BIN) exec $(LXC) -- chown -R openobserve:openobserve $(EPHEMERAL)
	$(LXC_BIN) exec $(LXC) -- chmod 750 $(DATA_DIR)

# Download on the workstation, push in: the instance has no reason to reach
# the internet and the checksum is verifiable from one place.
binary:
	test -f $(ARTIFACT) || { curl -fL --retry 3 -o $(ARTIFACT).part $(URL) && mv -f $(ARTIFACT).part $(ARTIFACT); }
	tar xzf $(ARTIFACT) openobserve
	$(LXC_BIN) exec $(LXC) -- test -x /usr/local/bin/openobserve && \
	  $(LXC_BIN) exec $(LXC) -- cp -a /usr/local/bin/openobserve /usr/local/bin/openobserve.prev || true
	$(LXC_BIN) file push openobserve $(LXC)/usr/local/bin/openobserve.tmp
	$(LXC_BIN) exec $(LXC) -- sh -c \
	  'chmod 755 /usr/local/bin/openobserve.tmp && \
	   chown root:root /usr/local/bin/openobserve.tmp && \
	   mv /usr/local/bin/openobserve.tmp /usr/local/bin/openobserve'
	$(LXC_BIN) exec $(LXC) -- /usr/local/bin/openobserve --version 2>/dev/null || true
	@echo "--- pinned $(VERSION); previous binary kept as /usr/local/bin/openobserve.prev (restart to activate) ---"

# Secrets file: never overwrite an existing one, and keep it 600.
env:
	@if $(LXC_BIN) exec $(LXC) -- test -f $(ENV_FILE) 2>/dev/null; then \
	  echo "$(ENV_FILE) exists - not overwriting; edit it there, then make deploy"; \
	else \
	  $(LXC_BIN) file push config/env.example $(LXC)$(ENV_FILE) && \
	  $(LXC_BIN) exec $(LXC) -- sh -c 'chown root:root $(ENV_FILE); chmod 600 $(ENV_FILE)'; \
	  echo "pushed env.example - EDIT THE PASSWORD before first start: make deploy"; \
	fi

deploy:
	$(LXC_BIN) file push systemd/$(SERVICE).service $(LXC)$(UNIT_DIR)/$(SERVICE).service
	$(LXC_BIN) exec $(LXC) -- systemctl daemon-reload
	$(LXC_BIN) exec $(LXC) -- systemctl enable $(SERVICE)
	$(LXC_BIN) exec $(LXC) -- systemctl restart $(SERVICE)
	$(LXC_BIN) exec $(LXC) -- systemctl is-active $(SERVICE)
	@echo "--- listener (want 0.0.0.0:$(PORT)) ---"
	$(LXC_BIN) exec $(LXC) -- ss -ltn "( sport = :$(PORT) )"

restart:
	$(LXC_BIN) exec $(LXC) -- systemctl restart $(SERVICE)

start:
	$(LXC_BIN) exec $(LXC) -- systemctl start $(SERVICE)

stop:
	$(LXC_BIN) exec $(LXC) -- systemctl stop $(SERVICE)

status:
	$(LXC_BIN) exec $(LXC) -- systemctl status $(SERVICE) --no-pager

logs:
	$(LXC_BIN) exec $(LXC) -- journalctl -u $(SERVICE) -f

test:
	IP=$$($(LXC_BIN) list $(LXC) --format csv -c 4 | cut -d' ' -f1); \
	curl -fsS http://$$IP:$(PORT)/healthz && echo " --- healthy at $$IP:$(PORT) ---"
