# Append-only offsite storage

Goal: someone who has root on the server, and so its storage key and the restic password, cannot destroy the backups. They can still *read* every
backup, so rotate all secrets after a break-in. `backup.sh` supports this with `RESTIC_APPEND_ONLY=1` for any storage that can refuse deletes.

**Tested** in local containers with fake data: backup, restore, refused deletes and overwrites, pruning from a second machine.
**Not tested** with a real provider account.

## Recommendation

**Hetzner Storage Box in Germany, restic through `rclone serve restic --append-only` as an SSH forced command, plus automatic snapshots.**
The server's key can only add data, a restore after an attack is a normal `restic restore <id>`, the price is fixed and low, and there is no
second server to maintain. A data processing agreement is available in the customer account.

1. One Storage Box per client. A sub-account for the server, whose `.ssh/authorized_keys` holds only this line:
   `restrict,command="rclone serve restic --stdio --append-only <repo>" ssh-ed25519 …`
2. Install that key by uploading the file, not with `install-ssh-key`, which adds it without the forced command.
3. The admin laptop uses the main account with its own key: `forget`, `prune`, `check`, `restic copy`.
4. The server never holds an account password, the laptop key or a Hetzner API token (the API can delete snapshots).

Check first with the real account: the forced command works for a sub-account, the server key is refused on port 22, the main account can prune
what the sub-account wrote, and a restore from a Storage Box snapshot works. The box and its snapshots are on one host, so keep a
second copy elsewhere (`restic copy`), above all if the server is at the same provider.

Why not something else:
- **Plain SFTP with snapshots only:** the key can delete the live repository, and automatic snapshots rotate.
- **S3 with Object Lock alone:** the retention starts at the upload, but new snapshots keep using old pack files, so an attacker may delete an old
  pack that today's snapshot needs. The key must also have no right to delete versions, and a restore needs a rollback of versions first.
- **Own `rest-server --append-only`:** as safe, but one more server to patch and watch.

## Rules for append-only
- **No `forget --prune` on the server** (`RESTIC_APPEND_ONLY=1`). It fails as soon as there is a snapshot to remove.
- **Prune with `--keep-within`, not `--keep-daily/weekly/monthly`.** An attacker can add junk snapshots with any date, and the count-based
  policy then drops the real ones. First `restic forget --tag db --keep-within 14d`, then `restic forget --keep-within 180d --prune`.
- **Look at `restic snapshots` before every prune.** Stop if there are unexpected dates, sizes or counts.
- **Do not trust `latest` after an incident.** Restore a chosen snapshot ID.
- An interrupted backup may leave a lock. It does not block the next backup, and the server may remove it.
- Watch the used space: a full box stops new backups but does not remove old ones.

Sources: [restic on append-only](https://restic.readthedocs.io/en/stable/060_forget.html) ·
[`rclone serve restic`](https://rclone.org/commands/rclone_serve_restic/) ·
[Storage Box](https://docs.hetzner.com/storage/storage-box/general) ·
[tutorial with the forced command](https://community.hetzner.com/tutorials/backing-up-k8s-cluster-to-storagebox/)
