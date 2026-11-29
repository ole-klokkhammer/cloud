# sandbox — one image for every sandbox this appliance creates.
#
# Debian + the toolset you reach for when doing ad-hoc work, plus the coding
# agents, so a freshly created sandbox is usable without a setup step:
# prime-agent, pi and opencode. Nothing per-project, per-provider or per-host is
# baked in: the workspace bind, the agent provider configs and any credentials
# arrive as mounts at runtime (see ../sandbox.sh), so one image serves a
# long-lived project sandbox, a parallel second one, and a throwaway one-shot
# alike.
#
# Trim or extend without editing this file:
#   --build-arg TOOLSET_BUILD=                       drop gcc/make/git-lfs/shellcheck
#   --build-arg EXTRA_PACKAGES="ffmpeg imagemagick"  add media/doc tooling
#   --build-arg INSTALL_PI=0 INSTALL_OPENCODE=0      drop agents you do not use
#   --build-arg PI_VERSION=1.7.0 OPENCODE_VERSION=2.4.2   pin a release
#
# All three agents are self-contained binaries (prime-agent is Rust, pi and
# opencode bundle their runtime), so there is no node base here and no CLI needs
# npm at run time. Each installs under /opt/agents/<name>, NOT under /root: the
# sandbox's /root is a volume, and anything installed inside it would freeze at
# volume-creation time instead of updating on rebuild. The one-line wrappers in
# /usr/local/bin exist for the same reason — keep them if you restructure.

FROM debian:trixie-slim

# Split so the expensive layer stays optional. All names verified in Debian trixie.
ARG TOOLSET_CORE="\
    ripgrep jq yq fzf moreutils gawk sqlite3 \
    file tree less bc vim-tiny procps psmisc lsof htop strace \
    iproute2 iputils-ping traceroute dnsutils curl wget openssh-client \
    rsync socat netcat-openbsd zip unzip zstd xz-utils \
    ca-certificates gnupg python3 mosquitto-clients poppler-utils \
    nano"
ARG TOOLSET_BUILD="build-essential pkg-config git git-lfs shellcheck"
ARG EXTRA_PACKAGES=""

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ${TOOLSET_CORE} ${TOOLSET_BUILD} ${EXTRA_PACKAGES} \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

# LXD client, static and version-pinned, so a sandbox can drive the homelab LXD
# servers over the network. The client certificate is NOT here: it lives in the
# sandbox's own volume (sandbox.sh --fleet prints the trust flow).
ARG LXD_VERSION=6.10.2
RUN curl -fsSL -o /usr/local/bin/lxc \
      "https://github.com/canonical/lxd/releases/download/lxd-${LXD_VERSION}/bin.linux.lxc.x86_64" \
 && chmod 0755 /usr/local/bin/lxc \
 && lxc --version

# --- pre-set-up coding agents -------------------------------------------------
# All three are pinned by version and each lands in /opt/agents/<name> with a
# wrapper in /usr/local/bin. Skip one with INSTALL_<name>=0, move one to another
# release with its VERSION arg. Upgrading in-sandbox (pi update, opencode
# upgrade, prime-agent install.sh) writes into the /root volume and shadows the
# pinned copy — bump the arg and rebuild instead.
#
# podman hands the RUN text to /bin/sh unchanged: the builder substitutes
# ${NAME} build args but does not collapse a doubled $$. So write the wrappers'
# "$@" with a single $ (single quotes keep the build shell off it, and "$@" is
# not a build-arg reference), and put any snippet with real shell variables in a
# file, where plain $t is just a variable. A $$ here would reach the shell as
# $$ — the build shell's PID.

# prime-agent, plus the uv-managed Python it provisions. The launcher resolves its
# payload relative to its own directory, so the whole tree moves together. Its bin
# dir stays on PATH (that is where the installer drops python3.11, and uv/uvx in
# some versions). The installer leaves absolute symlinks into /root/.local behind,
# so fix-moved-links.sh re-points them relative to the moved tree.
ARG INSTALL_PRIME_AGENT=1
ARG PRIME_AGENT_INSTALL_SH=https://app.primeintellect.ai/prime-agent/install.sh
ENV PATH="/opt/agents/prime-agent/bin:${PATH}" \
    UV_PYTHON_INSTALL_DIR=/opt/agents/prime-agent/share/uv
COPY fix-moved-links.sh /tmp/fix-moved-links.sh
RUN set -eux; \
    if [ "$INSTALL_PRIME_AGENT" = 1 ]; then \
      mkdir -p /opt/agents; \
      curl -fsSL "${PRIME_AGENT_INSTALL_SH}" | sh; \
      mv /root/.local /opt/agents/prime-agent; \
      sh /tmp/fix-moved-links.sh /opt/agents/prime-agent /root/.local; \
      printf '#!/bin/sh\nexec /opt/agents/prime-agent/bin/prime-agent "$@"\n' > /usr/local/bin/prime-agent; \
      chmod 0755 /usr/local/bin/prime-agent; \
      rm -rf /root/.local /root/.cache; \
      prime-agent --version; \
    fi; \
    rm -f /tmp/fix-moved-links.sh

# pi — the GitHub release tarball holds a self-contained binary next to its docs
# and themes; no node, no npm.
ARG INSTALL_PI=1
ARG PI_VERSION=1.7.0
RUN set -eux; [ "$INSTALL_PI" = 1 ] || exit 0; \
    mkdir -p /opt/agents; \
    curl -fsSL -o /tmp/pi.tar.gz \
      "https://github.com/earendil-works/pi/releases/download/v${PI_VERSION}/pi-linux-x64.tar.gz"; \
    tar -xzf /tmp/pi.tar.gz -C /opt/agents; \
    rm -f /tmp/pi.tar.gz; \
    printf '#!/bin/sh\nexec /opt/agents/pi/pi "$@"\n' > /usr/local/bin/pi; \
    chmod 0755 /usr/local/bin/pi; \
    pi --version

# opencode — the npm platform package is the native binary and nothing else.
# Swap the asset for cli-linux-x64-baseline (no AVX2) or cli-linux-arm64.
ARG INSTALL_OPENCODE=1
ARG OPENCODE_VERSION=2.4.2
RUN set -eux; [ "$INSTALL_OPENCODE" = 1 ] || exit 0; \
    mkdir -p /opt/agents/opencode; \
    curl -fsSL -o /tmp/opencode.tgz \
      "https://registry.npmjs.org/@opencode/cli-linux-x64/-/cli-linux-x64-${OPENCODE_VERSION}.tgz"; \
    tar -xzf /tmp/opencode.tgz -C /opt/agents/opencode --strip-components=2 package/bin/opencode; \
    chmod 0755 /opt/agents/opencode/opencode; \
    rm -f /tmp/opencode.tgz; \
    printf '#!/bin/sh\nexec /opt/agents/opencode/opencode "$@"\n' > /usr/local/bin/opencode; \
    chmod 0755 /usr/local/bin/opencode; \
    opencode --version

WORKDIR /workspace

CMD ["/bin/bash"]
