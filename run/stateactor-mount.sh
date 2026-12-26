#!/usr/bin/env bash
# stateactor-mount.sh <dir>: mount the XFS volume of a state-actor snapshot on <dir> (created on first use as <dir>.xfs, a sparse
# file on the box's ext4). The stateful suites recreate the container per test from the pristine datadir; on XFS (reflink=1)
# overlayfs copies a file up by reflink, so reth's ~300 GB mdbx.dat costs no copy per test. ext4 has no reflink.
# Size: SA_XFS_SIZE (default 1300G, sparse: only written blocks use disk). XFS writes freed blocks elsewhere before it reuses
# them, so the file grows past the data in it until fstrim punches the holes back: the build and every arm trim it.
set -euo pipefail
D=${1:?dir} IMG=$1.xfs
mountpoint -q "$D" && exit 0
if [ ! -e "$IMG" ]; then
	truncate -s "${SA_XFS_SIZE:-1300G}" "$IMG"
	sudo -n mkfs.xfs -q -m reflink=1 "$IMG"
fi
mkdir -p "$D"
L=$(sudo -n losetup -j "$IMG" | cut -d: -f1 | head -1)
[ -n "$L" ] || L=$(sudo -n losetup --direct-io=on -f --show "$IMG")
sudo -n mount -o noatime "$L" "$D"
sudo -n chown "$(id -u):$(id -g)" "$D"
