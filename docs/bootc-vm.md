# n8n sandbox runner bootc VM

`bootc.Containerfile` builds `ghcr.io/braccae/n8n-sandbox-runner-bootc`, an
AlmaLinux 10 [bootc](https://containers.github.io/bootc/) image that runs the
n8n sandbox runner **bare on the host** and uses the host Docker engine only to
manage sandbox containers.

This replaces the previous krun microVM/container layout with a full VM for a
stronger isolation boundary. The image targets x86_64 with standard virtio
devices so it can run on a libvirt/qemu host in rootless session mode.

## What is in the image

- `quay.io/almalinuxorg/almalinux-bootc:10` base.
- Docker Engine from Docker's EL10 repository (`docker-ce`, `docker-ce-cli`,
  `containerd.io`, buildx and compose plugins).
- `sandbox-runner` and `start-runner.sh` copied from
  `ghcr.io/n8n-io/n8n-sandbox-service-runner-dind:<version>`. The systemd unit
  runs `sandbox-runner` directly against the host Docker socket;
  `start-runner.sh` is kept for parity/debugging and expects the dind layout.
- `docker.service`/`docker.socket` and `n8n-sandbox-runner.service` enabled.
- `/etc/n8n-sandbox/runner.env` (mode 0600) with placeholders and
  `/etc/n8n-sandbox/tls/` (mode 0700) for mTLS material.
- `br_netfilter` loaded at boot plus the bridge sysctls Docker's network
  policy needs.

The sandbox runner version is pinned in one place: `ARG SANDBOX_VERSION` at
the top of `bootc.Containerfile`. The same value is substituted into
`runner.env` for `SANDBOX_RUNNER_DOCKER_SANDBOX_IMAGE`. Bump it together with
the API deployment.

## Build

```bash
# Container image (rootless podman)
just bootc-image

# Optional: re-run bootc validation
just bootc-lint

# Bootable qcow2 (rootful podman, uses bootc-image-builder)
just bootc-disk
```

Or directly:

```bash
podman build -f bootc.Containerfile -t localhost/n8n-sandbox-runner-bootc:latest .
```

CI (`.github/workflows/bootc-build.yml`) builds the image on every pull
request and pushes `ghcr.io/braccae/n8n-sandbox-runner-bootc` (`latest`,
`sha-*`, branch tags) from `main`. Only `linux/amd64` is built because the VM
target is x86_64.

The disk build writes `output/n8n-sandbox-runner-bootc/latest/qcow2/disk.qcow2`
using `build/config-img.toml` (user `core`, SSH key, 24 GiB minimum root).

## Run as a libvirt/qemu VM

The qcow2 works with UEFI firmware and virtio devices. Example with a bridge
NIC on a system-mode libvirt host:

```bash
sudo virt-install \
  --name n8n-sandbox-runner \
  --memory 4096 \
  --vcpus 2 \
  --disk path=output/n8n-sandbox-runner-bootc/latest/qcow2/disk.qcow2,format=qcow2,bus=virtio \
  --import \
  --os-variant=almalinux10 \
  --network bridge=br0,model=virtio \
  --graphics none \
  --console pty,target_type=serial \
  --boot uefi
```

`just bootc-vm` does the same on libvirt's default NAT network, which is handy
for a local test.

For a **rootless session-mode** host (`qemu:///session`), use user networking
and forward SSH through qemu instead of a bridge:

```bash
virt-install --connect qemu:///session ... \
  --network user,model=virtio \
  --qemu-commandline="-netdev user,id=hostnet0,hostfwd=tcp::2222-:22 -device virtio-net-pci,netdev=hostnet0"
```

The exact `hostfwd` syntax depends on how virt-install allocates the NIC; a
bridge or macvtap on a session bus is not available without privileges, so
user networking plus port forwarding is the portable option.

## First boot setup

1. Log in on the serial console (or SSH as `core` with the key from
   `build/config-img.toml`).

2. Put the mTLS material in `/etc/n8n-sandbox/tls/`. The API image ships the
   generator:

   ```bash
   podman run --rm -u 0 -v /tmp/tls:/tls \
     --entrypoint "" ghcr.io/n8n-io/n8n-sandbox-service-api:1.19.0 \
     bash /usr/local/bin/bootstrap-mtls.sh -o /tls \
       --api-san n8n-sandbox-api.example.com \
       --control-sans "n8n-sandbox-runner-1.example.com,localhost"
   ```

   Copy `runner/ca.crt`, `runner/grpc-client.crt`, `runner/grpc-client.key`,
   `runner/control-grpc-server.crt` and `runner/control-grpc-server.key` to
   `/etc/n8n-sandbox/tls/`. Keep the `api/` files for the API host. Use the
   SANs the two sides actually resolve each other by; `localhost` is included
   by the script for local testing.

3. Edit `/etc/n8n-sandbox/runner.env` (still mode 0600):

   ```bash
   sudoedit /etc/n8n-sandbox/runner.env
   sudo chmod 0600 /etc/n8n-sandbox/runner.env
   ```

   At minimum replace the placeholders for `SANDBOX_RUNNER_ID`,
   `SANDBOX_RUNNER_API_GRPC_ADDR`,
   `SANDBOX_RUNNER_REGISTRATION_GRPC_SERVER_NAME`,
   `SANDBOX_RUNNER_CONTROL_GRPC_ADVERTISE_ADDR`,
   `SANDBOX_RUNNER_HTTP_BASE_URL`, `SANDBOX_RUNNER_API_KEYS` and
   `SANDBOX_RUNNER_REGISTRATION_TOKEN`. Never bake secrets into the image;
   this file is the place for them.

4. The API needs the matching values, for example:

   ```bash
   SANDBOX_API_KEYS=<n8n client key>
   SANDBOX_API_RUNNER_API_KEY=<same as SANDBOX_RUNNER_API_KEYS>
   SANDBOX_API_RUNNER_REGISTRATION_TOKEN=<same as SANDBOX_RUNNER_REGISTRATION_TOKEN>
   SANDBOX_API_GRPC_TLS_CERT_FILE=/tls/api/grpc-server.crt
   SANDBOX_API_GRPC_TLS_KEY_FILE=/tls/api/grpc-server.key
   SANDBOX_API_GRPC_TLS_CLIENT_CA_FILE=/tls/api/ca.crt
   SANDBOX_API_RUNNER_CONTROL_GRPC_TLS_CA_FILE=/tls/api/ca.crt
   SANDBOX_API_RUNNER_CONTROL_GRPC_TLS_CERT_FILE=/tls/api/control-grpc-api-client.crt
   SANDBOX_API_RUNNER_CONTROL_GRPC_TLS_KEY_FILE=/tls/api/control-grpc-api-client.key
   SANDBOX_API_RUNNER_CONTROL_GRPC_TLS_SERVER_NAME=n8n-sandbox-runner-1.example.com
   ```

5. Start and check:

   ```bash
   sudo systemctl restart docker n8n-sandbox-runner
   systemctl status docker n8n-sandbox-runner
   journalctl -u n8n-sandbox-runner -f
   docker info
   ```

   A registered runner logs the registration/heartbeat against the API, and
   the API lists the runner under its configured ID.

## Updating

bootc updates are image-based and atomic:

```bash
sudo bootc upgrade          # fetch and stage the new image
sudo systemctl reboot       # boot into it
```

`bootc status` shows the staged and booted deployments. Use
`sudo bootc upgrade --check` to only check for an update.

## Rollback

If an update misbehaves:

```bash
sudo bootc rollback
sudo systemctl reboot
```

The previous deployment is kept and becomes current again. `bootc status`
shows which deployment is booted.

## Troubleshooting

- **Runner restarts in a loop**: `journalctl -u n8n-sandbox-runner` shows
  missing environment variables or unreadable TLS files. `runner.env` must be
  0600 and the TLS files readable by root.
- **Certificate errors**: the API SAN must match
  `SANDBOX_RUNNER_REGISTRATION_GRPC_SERVER_NAME`, and the runner's advertise
  host must be in the control-plane SANs (and in
  `SANDBOX_API_RUNNER_CONTROL_GRPC_TLS_SERVER_NAME` on the API).
- **`docker` fails to start**: check `journalctl -u docker` and that
  `br_netfilter` is loaded (`lsmod | grep br_netfilter`,
  `sysctl net.bridge.bridge-nf-call-iptables`).
