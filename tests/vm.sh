#!/usr/bin/env bash
# Throw-away Ubuntu 24.04 VM on the laptop for install and recovery drills. Guide: docs/test-vm.md
# Usage: tests/vm.sh init | start | reset | ssh [command...] | stop
#   init   create the clean disk (first boot with cloud-init, powers off by itself)
#   start  boot in the foreground; changes are kept until `reset`
#   reset  back to the clean disk (the VM must be stopped)
# Everything lives in $EIGEN_VM_DIR. ssh is published on 127.0.0.1 only; no sudo needed (group kvm).
set -euo pipefail

DIR="${EIGEN_VM_DIR:-$HOME/.cache/eigenstack-vm}"
PORT="${EIGEN_VM_PORT:-2222}"
MEM="${EIGEN_VM_MEM:-3072}"
IMAGE=noble-server-cloudimg-amd64.img
URL=https://cloud-images.ubuntu.com/noble/current
KEY="$DIR/id_ed25519"

die() { echo "ERROR: $*" >&2; exit 1; }

# the lock is held by qemu itself, so it is free again whenever the VM is gone
lock() { exec 8>"$DIR/.lock"; flock -n 8 || die "the VM is running"; }

boot() { # boot <disk> [extra qemu args]
    local disk="$1"; shift
    local -a scope=()
    if command -v systemd-run >/dev/null; then
        scope=(systemd-run --user --scope --quiet -p "MemoryMax=$((MEM + 1024))M" -p MemorySwapMax=0)
    fi
    "${scope[@]}" qemu-system-x86_64 -name eigenstack-test -enable-kvm -cpu host -smp 2 -m "$MEM" \
        -display none -serial "file:$DIR/console.log" -monitor none \
        -drive "file=$disk,if=virtio,format=qcow2,discard=unmap" \
        -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$PORT-:22" "$@"
}

cmd_init() {
    mkdir -p "$DIR/seed"; lock
    [ ! -e "$DIR/clean.qcow2" ] || die "$DIR/clean.qcow2 exists; remove it by hand to start over"
    if [ ! -e "$DIR/$IMAGE" ]; then
        curl -fL -o "$DIR/$IMAGE.part" "$URL/$IMAGE"
        mv "$DIR/$IMAGE.part" "$DIR/$IMAGE"
    fi
    (cd "$DIR" && curl -fsSL "$URL/SHA256SUMS" | grep " \*$IMAGE\$" | sha256sum -c -) || die "bad checksum: $DIR/$IMAGE"
    [ -e "$KEY" ] || ssh-keygen -q -t ed25519 -N '' -C eigenstack-test-vm -f "$KEY"
    printf 'instance-id: eigenstack-test\nlocal-hostname: eigen-test\n' >"$DIR/seed/meta-data"
    cat >"$DIR/seed/user-data" <<CONF
#cloud-config
users:
  - name: ops   # not 'admin': Ubuntu images have a group of that name, so useradd fails
    groups: sudo
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys: ["$(cat "$KEY.pub")"]
runcmd: ['id ops && test -s /home/ops/.ssh/authorized_keys && echo EIGEN-VM-READY >/dev/ttyS0']
power_state: {mode: poweroff, condition: true}
CONF
    rm -f "$DIR/clean.part"
    qemu-img create -q -f qcow2 -b "$DIR/$IMAGE" -F qcow2 "$DIR/clean.part" 25G
    # a FAT disk labelled "cidata" is a cloud-init NoCloud source
    boot "$DIR/clean.part" -drive "driver=vvfat,dir=$DIR/seed,label=cidata,read-only=on,if=virtio"
    grep -aq EIGEN-VM-READY "$DIR/console.log" || die "first boot did not finish, see $DIR/console.log"
    mv "$DIR/clean.part" "$DIR/clean.qcow2"
    echo "clean disk ready: $DIR/clean.qcow2"
}

new_disk() { qemu-img create -q -f qcow2 -b "$DIR/clean.qcow2" -F qcow2 "$DIR/run.qcow2"; }

cmd_start() {
    [ -e "$DIR/clean.qcow2" ] || die "run '$0 init' first"
    lock
    [ -e "$DIR/run.qcow2" ] || new_disk
    echo "booting; log in from another terminal: $0 ssh"
    boot "$DIR/run.qcow2"
}

cmd_reset() {
    [ -e "$DIR/clean.qcow2" ] || die "run '$0 init' first"
    lock
    rm -f "$DIR/run.qcow2" "$DIR/known_hosts"
    new_disk
    echo "back to the clean disk"
}

cmd_ssh() {
    exec ssh -i "$KEY" -p "$PORT" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new \
        -o UserKnownHostsFile="$DIR/known_hosts" -o ConnectTimeout=5 ops@127.0.0.1 "$@"
}

case "${1:-}" in
    init)  cmd_init ;;
    start) cmd_start ;;
    reset) cmd_reset ;;
    ssh)   shift; cmd_ssh "$@" ;;
    stop)  cmd_ssh sudo poweroff ;;
    *)     echo "usage: $0 init | start | reset | ssh [command...] | stop" >&2; exit 2 ;;
esac
