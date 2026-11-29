#!/bin/sh
# fix-moved-links.sh - re-point symlinks that a moved tree left dangling.
#
#   sh fix-moved-links.sh <new-root> <old-prefix>
#
# The prime-agent installer writes absolute symlinks under $HOME/.local, so the
# tree only works where it was installed. The Dockerfile moves that tree to
# /opt/agents/prime-agent, which turns every one of those links into a dangling
# one. This rewrites each link relative to its own directory, so the tree keeps
# working wherever it lands.
#
# Why it is a file and not a RUN line: podman hands the RUN text to /bin/sh
# unchanged, so a shell variable escaped as $$t in a Dockerfile reaches the
# shell as $$t and expands to the build shell's PID plus a literal t. In here,
# plain $t is just a shell variable.

set -eu

if [ "$#" -ne 2 ]; then
    printf 'usage: %s <new-root> <old-prefix>\n' "$0" >&2
    exit 2
fi

root=$1
old=$2
[ -d "$root" ] || { printf 'no such directory: %s\n' "$root" >&2; exit 1; }

find "$root" -type l -lname "$old/*" -exec sh -c '
    link=$1
    root=$2
    old=$3
    target=$(readlink "$link")
    absolute=$root/${target#"$old"/}
    relative=$(realpath -m --relative-to="$(dirname "$link")" "$absolute")
    ln -sfn "$relative" "$link"
' _ {} "$root" "$old" \;
