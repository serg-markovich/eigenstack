# Offsite storage: proposal

**Status:** `backup.sh` supports this with `RESTIC_APPEND_ONLY=1` for any storage that can refuse deletes. The provider below is a
recommendation and has not been tested with a real account.

## Requirement
- Someone who has root on the server, and so its storage key and the restic password, cannot destroy the restore path.
- The data stays in Germany, or at least in the EU, under a data processing agreement (DPA/AVV).
- One person can run it for several small clients.

Out of scope: the same attacker can still *read* every backup, because the server holds the restic password.
After an incident, rotate every secret in `.env`.

## Recommendation
**Hetzner Storage Box in Germany, with restic going through `rclone serve restic --append-only` as an SSH forced command,
plus automatic snapshots.**

- The server's key can only add data. It gets no shell and no SFTP, and deletes and overwrites are refused.
- After an attack the repository is still in place: pick a snapshot from before the attack and restore it. The S3 options
  need a rollback of object versions first.
- Storage Box snapshots are a second layer, against a mistake or a stolen key on the admin laptop.
- One fixed price and no server to maintain.

Setup outline:
1. One Storage Box per client. A sub-account for the server, whose `.ssh/authorized_keys` holds only this line:
   `restrict,command="rclone serve restic --stdio --append-only <repo>" ssh-ed25519 …`
2. The laptop uses the main account with its own key: `forget`, `prune`, `check`, `restic copy`.
3. The server never holds an account password, the laptop key or a Hetzner API token (the API can delete snapshots).
4. Install the server key by uploading that file, not with `install-ssh-key`, which adds it without the forced command.

## Comparison
Prices are per month without VAT, read on 2026-12-24 for about 100 GB.

| | Storage Box + append-only | Hetzner Object Storage | IONOS Object Storage | Own `rest-server --append-only` |
|---|---|---|---|---|
| Stolen server key can | add data, fill the box, remove lock files, read | by default read, write and delete in every bucket of the project; with a bucket policy only what it allows | what the bucket policy allows | add data, fill the disk, remove lock files, read |
| It cannot | delete or overwrite backups, write to snapshots | delete object versions, if the policy leaves that out or the version is under Object Lock | same | delete or overwrite backups |
| Restricted access | sub-account (own directory) + forced command | bucket policy per key; keys in a separate project | bucket policy per user | user per repository (`--private-repos`) |
| Second layer | 10 manual + 10 automatic snapshots (1 TB plan) | versioning, Object Lock | versioning, Object Lock | you build it |
| Prune from the laptop | normal, over SFTP | adds delete markers; space is freed only when old versions expire | same | locally or over SSH |
| Restore after an attack | normal `restic restore <id>` | if objects were overwritten or hidden: read the versions from before the attack, then restore | same | normal |
| Location | Germany or Finland | Falkenstein, Nuremberg, Helsinki | Frankfurt, Berlin (also Spain, USA) | your choice |
| Price | €3.20 (1 TB) | €6.49 (1 TB included) | about €0.70 (€0.007/GB) + traffic out + old versions | a second server |
| DPA | in the customer account | same | part of the terms since 2022-07-19 | from the server's provider |
| Work for one person | low | medium: policy, lifecycle, rollback | medium | high: patching, TLS, monitoring |

- **OVHcloud** also has Object Lock and per-user policies. Its bucket owner keeps full access unless a policy denies it
  explicitly, so the server needs a user that does not own the bucket. Price and DPA were not checked.
- **Storage Box over plain SFTP with snapshots only** is weaker: the key can delete the live repository, and automatic snapshots
  rotate. With 10 daily slots, damage that stays unnoticed for 10 days is permanent.
- **Backblaze B2**, the other option in `docs/plan.md`, conflicts with the goal of a German append-only backup, which rules
  B2 out. Its technical protection was not examined.

**Object Lock alone is not enough for restic.** Retention starts when a file is uploaded, but new snapshots keep
using old pack files. With 30 days of retention, a key that may delete versions can destroy a 31-day-old pack that
today's snapshot needs. The key must also have no right to delete versions.

## Rules for append-only
- **No `forget --prune` on the server** (`RESTIC_APPEND_ONLY=1`). It fails as soon as there is a snapshot to remove.
- **Prune with `--keep-within`, not `--keep-daily/weekly/monthly`.** An attacker can add junk snapshots with any date, and the
  count-based policy then drops the real ones. `--keep-within 180d` keeps both. It protects only inside that window. The hourly database copies need less: first `restic forget --tag db --keep-within 14d`, then
  `restic forget --keep-within 180d --prune`.
- **Look at `restic snapshots` before every prune.** Stop if there are unexpected dates, sizes or counts.
- **Do not trust `latest` after an incident.** An attacker can create it. Restore a chosen snapshot ID.
- An interrupted backup may leave a lock. It did not block the next backup, and the server may remove it.
- Watch the used space: a full box stops new backups but does not remove old ones.

## Test results
Local throw-away containers with fake data: restic 0.20.0 and 0.16.4 (the Ubuntu 24.04 version), rclone 1.76, rest-server 0.15.0 and
MinIO. They show how the software behaves, not how a provider behaves.

| Test | Result |
|---|---|
| Append-only over SSH forced command: backup with the server key | works on both restic versions, no locks left |
| `forget` of a snapshot, with and without `--prune` | refused, exit code not 0 |
| Delete and overwrite of config, index, pack and snapshot files over HTTP (rclone and rest-server) | all refused with 403 |
| Shell `rm -rf`, SFTP, and asking for rclone without `--append-only` | none had an effect; the forced command wins |
| Restore after these attempts | identical to the source, `check --read-data` clean |
| Junk snapshots, one dated later the same day and one next year (dry run) | `--keep-daily 7 --keep-weekly 5 --keep-monthly 6` would remove the real latest snapshot; `--keep-within 180d` keeps all |
| `forget --prune` with the laptop key over SFTP | works, and the next server backup and `check` pass |
| `restic copy` to a local repository (0.16.4) | works, restore identical |
| S3 key without delete rights except on `locks/` | backup works, delete refused |
| Same key overwriting objects | **possible**: restic can no longer open the repository |
| S3 key that may delete: remove every object | bucket looks empty; locked versions could not be deleted, even by the admin |
| Restore from the versions before the attack (`rclone` `version_at`) | identical to the source |

## Not verified until a real account exists
- That the Storage Box honours the forced command, with `restrict`, for a sub-account. A tutorial on Hetzner's community site shows this
  setup without `restrict`; the product docs name only rclone's restic backend over SSH.
- That the server key is refused on port 22, which cannot be switched off and uses its own key format.
- That a repository written through the sub-account can be pruned from the main account.
- Restore from a Storage Box snapshot, and whether a sub-account can see snapshots.
- Which rclone version the Storage Box runs, and restore speed.
- The Object Storage policies on Hetzner and IONOS; only MinIO was tested.

A Storage Box sits on one host with RAID, and its snapshots are on the same box. The copy on the laptop covers its loss, and the loss
of the Hetzner account. If the VPS is also at Hetzner, both depend on one provider, so that copy matters more. Client
setups have no laptop copy in the current plan and need their own answer.

## Suggested line for `docs/decisions.md`
> - 2026-12-24: Offsite backups go to a Hetzner Storage Box in Germany through `rclone serve restic --append-only` as an SSH forced
>   command, with automatic snapshots; pruning only from the admin laptop with `--keep-within`. Reason: a stolen server key
>   cannot delete or overwrite backups, restore needs no version rollback, fixed low price. Not Backblaze B2: the backup must be German.

## Sources
Read on 2026-12-24.
- restic: [append-only and `forget`](https://restic.readthedocs.io/en/stable/060_forget.html) ·
  [rclone backend over SSH](https://restic.readthedocs.io/en/stable/030_preparing_a_new_repo.html) ·
  [rest-server](https://github.com/restic/rest-server)
- rclone: [`serve restic`](https://rclone.org/commands/rclone_serve_restic/)
- Hetzner Storage Box: [prices](https://www.hetzner.com/storage/storage-box/) ·
  [overview and sub-accounts](https://docs.hetzner.com/storage/storage-box/general) ·
  [snapshots](https://docs.hetzner.com/storage/storage-box/snapshots) ·
  [SSH access](https://docs.hetzner.com/storage/storage-box/access/access-ssh-rsync-borg/) ·
  [SSH keys](https://docs.hetzner.com/storage/storage-box/ssh-keys/add-ssh-keys/) ·
  [protocols and ports](https://docs.hetzner.com/storage/storage-box/access/access-overview/) ·
  [community tutorial with the forced command](https://community.hetzner.com/tutorials/backing-up-k8s-cluster-to-storagebox/)
- Hetzner Object Storage: [prices and locations](https://www.hetzner.com/storage/object-storage/) ·
  [key restrictions](https://docs.hetzner.com/storage/object-storage/faq/s3-credentials) ·
  [Object Lock](https://docs.hetzner.com/storage/object-storage/howto-protect-objects/protect-object-lock-retention)
- Hetzner: [DPA](https://docs.hetzner.com/general/general-terms-and-conditions/data-privacy-faq/)
- IONOS: [Object Lock](https://docs.ionos.com/cloud/backup-and-storage/ionos-object-storage/settings/object-lock) ·
  [bucket policy](https://docs.ionos.com/cloud/backup-and-storage/ionos-object-storage/settings/bucket-policy) ·
  [locations](https://docs.ionos.com/cloud/backup-and-storage/ionos-object-storage/endpoints) ·
  [prices](https://docs.ionos.com/cloud/support/general-information/price-list/ionos-cloud-eur-en) ·
  [DPA](https://www.ionos.de/hilfe/index.php?id=3212)
- OVHcloud: [Object Lock](https://docs.ovhcloud.com/de/guides/storage-and-backup/object-storage/s3-managing-object-lock) ·
  [access policies](https://docs.ovhcloud.com/de/guides/storage-and-backup/object-storage/s3-identity-and-access-management)
- Ubuntu 24.04: [restic package](https://packages.ubuntu.com/noble/restic)
