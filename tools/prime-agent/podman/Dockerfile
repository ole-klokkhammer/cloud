FROM node:24

# Agent state dir; mounted as a named volume at runtime.
ENV PRIME_AGENT_CODING_AGENT_DIR=/home/agent/.prime/agent
RUN mkdir -p /home/agent/.prime/agent /workspace

# LLM provider config is NOT baked in: agent.sh bind-mounts podman/models.json
# (the repo copy) live at /home/agent/.prime/agent/models.json. Without that
# mount the container simply has no provider config until you register a
# workspace.
RUN curl -fsSL https://app.primeintellect.ai/prime-agent/install.sh | sh

# install.sh (run as root here) lands in /root/.local/bin and patches shell rc
# files, which `podman exec prime-agent` never sources. Put it on the ENV PATH.
ENV PATH="/root/.local/bin:${PATH}"

# LXD client, static and version-pinned, so a sandbox can drive the homelab LXD
# servers over the network (skill: .agents/skills/lxc-remote). Client
# certificates are NOT baked in: agent.sh mounts a per-sandbox named volume at
# /root/.config/lxc, so a trusted cert survives rebuilds and re-registration.
ARG LXD_VERSION=6.10.2
RUN curl -fsSL -o /usr/local/bin/lxc \
      "https://github.com/canonical/lxd/releases/download/lxd-${LXD_VERSION}/bin.linux.lxc.x86_64" \
 && chmod 0755 /usr/local/bin/lxc \
 && lxc --version

WORKDIR /workspace
