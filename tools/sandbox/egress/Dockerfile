# Shared egress proxy for the sandbox appliance: one squid every sandbox can be
# pointed at, on its own isolated podman network (see ../sandbox.sh, 'proxy'
# command).
#
# The proxy joins ONLY the proxy network — never the default one — and publishes
# no ports, so sandboxes reach it at http://<prefix>-proxy:3128 through podman
# DNS, and nothing on the host reaches it at all.
#
# Access rules live in .sandbox/squid.conf (seeded from squid.conf.example by
# 'sandbox.sh init') and are bind-mounted into the running proxy by
# sandbox.sh, so edits apply on 'proxy restart' with no rebuild. The COPY below
# is only a fallback for running this image without the bind.

FROM debian:trixie-slim

# curl: used by 'sandbox.sh proxy start' to health-check the full path
# (client -> squid -> DNS -> target) from inside the proxy itself.
RUN apt-get update \
 && apt-get install -y --no-install-recommends squid ca-certificates curl \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

COPY squid.conf.example /etc/squid/squid.conf

EXPOSE 3128

# -N -Y: stay in the foreground without daemonising, so 'podman logs' works.
CMD ["squid", "-N", "-Y", "-f", "/etc/squid/squid.conf"]