# n8n-sandbox-runner-bootc: a bootc VM image that runs the n8n sandbox runner
# bare on the host and uses the host Docker engine to manage sandbox
# containers. It replaces the krun microVM/container layout with a full VM for
# a stronger isolation boundary.
#
# The sandbox runner version is pinned in exactly one place: SANDBOX_VERSION.
# It must match the n8n-sandbox-service API deployment version.
ARG SANDBOX_VERSION=1.19.0

# Pull the runner binary and its dind entrypoint from the upstream image.
# Only these two files are copied into the bootc image; the inner Docker
# engine from this image is deliberately not used.
FROM ghcr.io/n8n-io/n8n-sandbox-service-runner-dind:${SANDBOX_VERSION} AS src

FROM quay.io/almalinuxorg/almalinux-bootc:10 AS base

# Docker Engine for EL10. The repository file is vendored so builds do not
# depend on $releasever resolving correctly on AlmaLinux.
COPY repos/docker-ce.repo /etc/yum.repos.d/docker-ce.repo

FROM base AS final

LABEL containers.bootc=1
LABEL org.opencontainers.image.title="n8n-sandbox-runner-bootc" \
      org.opencontainers.image.description="bootc VM image running the n8n sandbox runner on the host with Docker managing sandbox containers" \
      org.opencontainers.image.source="https://github.com/braccae/n8n-runner" \
      org.opencontainers.image.url="https://github.com/braccae/n8n-runner" \
      org.opencontainers.image.vendor="braccae" \
      io.artifacthub.package.keywords="bootc,n8n,sandbox,runner,docker" \
      io.artifacthub.package.license="Apache-2.0"

# --allowerasing: the AlmaLinux bootc base ships podman, whose docker shim can
# conflict with the real docker CLI. Replace the shim instead of failing.
RUN dnf install -y --allowerasing \
        docker-ce \
        docker-ce-cli \
        containerd.io \
        docker-buildx-plugin \
        docker-compose-plugin \
        iproute \
        iptables-nft \
        procps-ng \
        tar \
        xfsprogs \
    && dnf clean all \
    && rm -rf /var/cache/dnf /var/lib/dnf /var/log/dnf* /var/log/hawkey.log

# The runner is a static Go binary, so copying it out of the Alpine-based src
# stage is safe. start-runner.sh is shipped for parity/debugging; the systemd
# unit below runs sandbox-runner directly against the host Docker socket.
COPY --from=src /usr/local/bin/sandbox-runner /usr/local/bin/sandbox-runner
COPY --from=src /usr/local/bin/start-runner.sh /usr/local/bin/start-runner.sh

COPY rootfs/bootc/ /

# Fill the sandbox image tag from the single pinned version, lock down the
# configuration material, and enable the services that make this a runner VM.
ARG SANDBOX_VERSION
RUN sed -i "s/@SANDBOX_VERSION@/${SANDBOX_VERSION}/g" /etc/n8n-sandbox/runner.env \
    && install -d -m 0700 /etc/n8n-sandbox/tls \
    && chmod 0700 /etc/n8n-sandbox/tls \
    && chmod 0600 /etc/n8n-sandbox/runner.env \
    && chmod 0440 /etc/sudoers.d/90-n8n-sandbox-wheel \
    && rm -f /var/cache/ldconfig/aux-cache \
    && systemctl enable docker.service docker.socket n8n-sandbox-runner.service

RUN bootc container lint

ENTRYPOINT [ "/sbin/init" ]
