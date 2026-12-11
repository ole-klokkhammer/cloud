# mcp contextforge

https://github.com/IBM/mcp-context-forge


## One-time prep on core:pods

```bash
sudo zfs create -o compression=lz4 -o atime=off -o xattr=sa -o acltype=posixacl -o recordsize=1M ssd/appdata/mcp
```