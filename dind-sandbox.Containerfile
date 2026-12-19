# Custom n8n DinD sandbox image.
#
# Kernel overlayfs refuses a remote (virtio-fs) upper, so the entrypoint puts
# Docker's data root on xfs inside a sparse loop image and trims it
# periodically. No extra packages are needed: the base image already ships
# losetup, mkfs.xfs, mount, blkid and fstrim.
#
# The image is created on first start under /var/lib/docker, so mounting that
# path as a volume keeps the Docker data across container restarts.
#
# Runtime requirements:
#   - --privileged (loop devices, mount, and the usual dind capabilities)
FROM docker.io/n8nio/n8n-sandbox-service-runner-dind:1.19.0

USER root

COPY dind-xfs-entrypoint.sh /usr/local/bin/dind-xfs-entrypoint.sh
RUN chmod +x /usr/local/bin/dind-xfs-entrypoint.sh

# Sparse image size and how often free blocks are discarded (seconds).
ENV DIND_DISK_SIZE=20G \
    DIND_TRIM_INTERVAL=900

ENTRYPOINT ["/usr/local/bin/dind-xfs-entrypoint.sh"]
