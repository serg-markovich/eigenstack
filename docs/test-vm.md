# Test VM

A throw-away Ubuntu 24.04 VM on the laptop: try an install, an image update or a recovery without touching the VPS.
It has no public IP, so the real Let's Encrypt and DNS are not covered.

Needs `sudo apt install qemu-system-x86 qemu-utils` and membership in the `kvm` group. 4 GB of free RAM, about 15 GB of disk.

```bash
tests/vm.sh init     # once: download the image (600 MB), first boot, clean disk
tests/vm.sh start    # runs in the foreground; ssh on 127.0.0.1:2222
tests/vm.sh ssh      # second terminal; user ops, sudo without a password
tests/vm.sh stop
tests/vm.sh reset    # back to the clean disk, takes seconds
```

Files are in `~/.cache/eigenstack-vm` (`EIGEN_VM_DIR` changes that); boot problems: `console.log` there.

## Test a local branch

Nothing has to be pushed:

```bash
git bundle create /tmp/eigenstack.bundle HEAD
tests/vm.sh ssh 'cat > eigenstack.bundle' < /tmp/eigenstack.bundle
tests/vm.sh ssh 'git clone -q eigenstack.bundle eigenstack'
```

## Real-stack test

The same test that CI runs for changes to compose, scripts and Traefik, with a local certificate authority instead of Let's Encrypt.
In the VM, with Docker and the tools of [host-setup.md §1](host-setup.md#1-admin-user-and-docker), but **without** a set-up stack:

```bash
cd ~/eigenstack
EIGEN_STACK_TEST=1 tests/stack.sh              # install, users, backup, restore test, loss of everything, recovery: about 3 minutes
EIGEN_STACK_TEST=1 tests/stack.sh single       # Vaultwarden alone, then n8n added and removed
EIGEN_STACK_TEST=1 tests/stack.sh product      # an example product with PostgreSQL and Redis: releases, backup, a damaged table, recovery
EIGEN_STACK_TEST=1 tests/stack.sh upgrade      # newest tag with data → this tree; another version: upgrade <git-ref>
```

It deletes the containers and volumes of the stack and unused images, so it refuses to run where `.env` or `/etc/eigenstack` exist.
`KEEP=1` leaves the stack running for a look.

## Offsite storage for a drill

The laptop plays the storage, append-only like the real one should be. The VM reaches it at `10.0.2.2`:

```bash
rclone serve restic --append-only --addr 127.0.0.1:8000 /path/to/empty/folder     # on the laptop
# /etc/eigenstack/restic.env in the VM: RESTIC_REPOSITORY=rest:http://10.0.2.2:8000/ and any RESTIC_PASSWORD
```

Use fake data only.
