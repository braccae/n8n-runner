set shell := ["bash", "-c"]

IMAGE_NAME  := "n8n-sandbox-runner-bootc"
IMAGE_TAG   := "latest"
LOCAL_IMAGE := "localhost/" + IMAGE_NAME + ":" + IMAGE_TAG
OUTPUT_DIR  := "output/" + IMAGE_NAME + "/" + IMAGE_TAG
DISK_IMAGE  := OUTPUT_DIR + "/qcow2/disk.qcow2"

# Build the bootc container image locally (rootless podman).
bootc-image:
    podman build -f bootc.Containerfile -t {{LOCAL_IMAGE}} .

# Re-run the bootc validation checks against the built image.
bootc-lint:
    podman run --rm --entrypoint "" {{LOCAL_IMAGE}} bootc container lint

# Build a bootable qcow2 from the local image. Needs rootful podman because
# bootc-image-builder creates loop devices and mounts filesystems.
bootc-disk:
    #!/bin/bash
    set -euo pipefail
    mkdir -p "{{OUTPUT_DIR}}"
    podman save "{{LOCAL_IMAGE}}" | sudo podman load
    sudo podman run \
        --rm \
        -it \
        --privileged \
        --pull=newer \
        --security-opt label=type:unconfined_t \
        -v ./build/config-img.toml:/config.toml:ro \
        -v ./{{OUTPUT_DIR}}:/output \
        -v /var/lib/containers/storage:/var/lib/containers/storage \
        quay.io/centos-bootc/bootc-image-builder:latest \
        --type qcow2 \
        --use-librepo=True \
        --rootfs xfs \
        "{{LOCAL_IMAGE}}"
    sudo chown -fR "${SUDO_UID:-$(id -u)}:${SUDO_GID:-$(id -g)}" ./output

# Boot the qcow2 under libvirt (system mode, default NAT network).
# Usage: just bootc-vm [disk=output/.../disk.qcow2] [memory=4096] [vcpus=2]
bootc-vm disk=DISK_IMAGE memory='4096' vcpus='2':
    #!/bin/bash
    set -euo pipefail
    VM_NAME="n8n-sandbox-runner-$(date +%s)"
    VM_DISK="/var/lib/libvirt/images/${VM_NAME}.qcow2"
    sudo cp "{{disk}}" "$VM_DISK"
    sudo virt-install \
        --name "$VM_NAME" \
        --memory {{memory}} \
        --vcpus {{vcpus}} \
        --disk path="$VM_DISK",format=qcow2,bus=virtio \
        --import \
        --os-variant=almalinux10 \
        --network network=default,model=virtio \
        --graphics none \
        --console pty,target_type=serial \
        --noautoconsole \
        --boot uefi
    echo "VM $VM_NAME started."
    echo "  console: sudo virsh console $VM_NAME"
    echo "  ip:      sudo virsh domifaddr $VM_NAME"

# Destroy all local test VMs created by bootc-vm.
bootc-vm-clean:
    #!/bin/bash
    set -euo pipefail
    for vm in $(sudo virsh list --all --name | grep '^n8n-sandbox-runner-' || true); do
        sudo virsh destroy "$vm" 2>/dev/null || true
        sudo virsh undefine "$vm" --remove-all-storage --nvram 2>/dev/null || \
            sudo virsh undefine "$vm" --remove-all-storage 2>/dev/null || true
        echo "removed $vm"
    done
