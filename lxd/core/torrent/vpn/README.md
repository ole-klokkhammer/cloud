# wireguard

Host-side WireGuard (Proton) inside the `core:torrent` LXC, driven by
`wg-quick` and a Makefile. Alternative to gluetun: no container, no
`NET_ADMIN`/`SYS_MODULE` env block, one config file.

```bash
cp wg0.conf.example wg0.conf      # paste keys + endpoint from account.protonvpn.com
make install                      # wireguard-tools, iptables, natpmpc in the LXC
make check                        # tun device, kernel module, placeholders
make deploy                       # /etc/wireguard/wg0.conf (0600) + port-forward script
make up                           # systemctl enable --now wg-quick@wg0
make egress                       # from your workstation: core IP vs LXC exit IP
make port-forward                 # keeps the Proton port mapping leased
```
