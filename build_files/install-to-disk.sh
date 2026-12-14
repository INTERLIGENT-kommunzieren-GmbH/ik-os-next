#!/bin/bash
# Installs an ik-os-next image onto a disk image, the way Dakota builds its
# own (Justfile: generate-bootable-image). bootc-image-builder cannot: it runs
# lsinitrd inside the image, and Dakota ships no dracut tools.
#
# Usage (as root): install-to-disk.sh <image-ref> <raw|qcow2> <output-dir>
# Writes <output-dir>/<type>/disk.<type>. The image must be in root's
# containers-storage.

set -ouex pipefail

IMAGE=$1
TYPE=$2
OUT_DIR=$3

case "$TYPE" in
raw | qcow2) ;;
*) echo "unsupported disk type: ${TYPE}" >&2; exit 1 ;;
esac
command -v podman >/dev/null
if [ "$TYPE" = qcow2 ]; then command -v qemu-img >/dev/null; fi
podman image exists "$IMAGE"

DISK_DIR="${OUT_DIR}/${TYPE}"
mkdir -p "$DISK_DIR"
DISK_DIR=$(realpath "$DISK_DIR")
rm -f "${DISK_DIR}/disk.raw" "${DISK_DIR}/disk.qcow2"
truncate -s 30G "${DISK_DIR}/disk.raw"

# Same flags as Dakota's recipe. Root filesystem and kernel arguments come
# from the image's /usr/lib/bootc/install and kargs.d.
#
# bootc reads the new partition types back with lsblk, but Dakota's lsblk
# returns none: it's built without libudev, and its blkid path never probes.
# bootc falls back to `blkid -p` only when /run/udev/data is missing, and it
# replaces any /run/udev that isn't on the host's filesystem (it compares
# fsids). An empty directory on the host's /run passes that check and hides
# the udev database, so bootc uses blkid.
NO_UDEV=$(mktemp -d -p /run ik-no-udev.XXXXXX)
[ "$(stat -f -c %i /run/udev)" = "$(stat -f -c %i "$NO_UDEV")" ]
podman run --rm --privileged --pid=host \
    --security-opt label=type:unconfined_t \
    -e RUST_LOG="${RUST_LOG:-info}" \
    -v /var/lib/containers:/var/lib/containers \
    -v /dev:/dev \
    -v "${NO_UDEV}:/run/udev" \
    -v "${DISK_DIR}:/data" \
    "$IMAGE" \
    bootc install to-disk \
    --via-loopback /data/disk.raw \
    --filesystem xfs \
    --wipe \
    --composefs-backend \
    --bootloader systemd \
    --karg systemd.firstboot=no

rmdir "$NO_UDEV"

if [ "$TYPE" = qcow2 ]; then
    qemu-img convert -O qcow2 "${DISK_DIR}/disk.raw" "${DISK_DIR}/disk.qcow2"
    rm "${DISK_DIR}/disk.raw"
fi
ls -ls "$DISK_DIR"
