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

## Offsite storage for a drill

The laptop plays the storage, append-only like the real one should be. The VM reaches it at `10.0.2.2`:

```bash
rclone serve restic --append-only --addr 127.0.0.1:8000 /path/to/empty/folder     # on the laptop
# /etc/eigenstack/restic.env in the VM: RESTIC_REPOSITORY=rest:http://10.0.2.2:8000/ and any RESTIC_PASSWORD
```

Use fake data only.
