#!/bin/sh
# Entrypoint wrapper for the n8n DinD sandbox under krun.
#
# Kernel overlayfs refuses a remote (virtio-fs) upper, so Docker's data root
# is placed on xfs inside a sparse loop image. The image is created on first
# start, mounted with project quotas (so the upstream disk-quota pool logic in
# start-runner.sh keeps working), and trimmed periodically so deleted layers
# return their space to the host.
#
# The upstream start-runner.sh already creates/mounts its own quota pool when
# SANDBOX_RUNNER_DEFAULT_DISK_QUOTA_MB > 0; this wrapper makes the xfs backing
# unconditional (it is faster than virtio-fs for metadata) and adds trimming.
set -u

log() { echo "[dind-xfs] $*" >&2; }

IMAGE="${DIND_DISK_IMAGE:-/var/lib/docker/docker.img}"
SIZE="${DIND_DISK_SIZE:-20G}"
TRIM_INTERVAL="${DIND_TRIM_INTERVAL:-900}"
DATA_ROOT=/var/lib/docker

mount_pool() {
    [ -e /dev/loop-control ] || mknod /dev/loop-control c 10 237 2>/dev/null || true
    [ -e /dev/loop0 ] || mknod /dev/loop0 b 7 0 2>/dev/null || true

    mkdir -p "$DATA_ROOT"
    if [ ! -e "$IMAGE" ]; then
        log "creating sparse ${SIZE} image at ${IMAGE}"
        truncate -s "$SIZE" "$IMAGE" || return 1
    fi

    # busybox blkid ignores "-o value -s TYPE", so parse the TYPE tag.
    fstype="$(blkid "$IMAGE" 2>/dev/null | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p')"
    case "$fstype" in
        xfs) ;;
        "")
            log "formatting ${IMAGE}"
            # Same compatibility options as the upstream runner pool: hosts
            # older than Linux 6.12 cannot mount parent pointers/exchange.
            mkfs.xfs -m crc=1,reflink=1 -i exchange=0 -n parent=0 -L sandboxes -q "$IMAGE" || return 1
            ;;
        *)
            log "error: ${IMAGE} contains ${fstype}; refusing to format"
            return 1
            ;;
    esac

    mount -o loop,prjquota "$IMAGE" "$DATA_ROOT" 2>/dev/null && return 0
    log "prjquota mount failed; retrying without quotas"
    mount -o loop "$IMAGE" "$DATA_ROOT"
}

had_image=0
[ -e "$IMAGE" ] && had_image=1

if grep -q " ${DATA_ROOT} xfs " /proc/mounts; then
    log "using existing mount on ${DATA_ROOT}"
elif mount_pool; then
    log "storage pool mounted: ${IMAGE} on ${DATA_ROOT}"
elif [ "$had_image" -eq 1 ]; then
    # There is data in the image; do not silently run on virtio-fs instead.
    log "error: could not mount existing ${IMAGE}"
    exit 1
else
    log "warning: could not set up the xfs storage pool; continuing without it"
fi

# Discard free blocks in the xfs image; loop forwards this to the sparse
# backing file, so the host reclaims space after layers are pruned.
if grep -q " ${DATA_ROOT} xfs " /proc/mounts; then
    (
        while sleep "$TRIM_INTERVAL"; do
            fstrim "$DATA_ROOT" >/dev/null 2>&1 || true
        done
    ) &
fi

# Debug escape hatch: `podman run ... sh` gives a shell with the pool mounted.
if [ "$#" -gt 0 ]; then
    exec "$@"
fi

exec /sbin/tini -- /usr/local/bin/start-runner.sh
