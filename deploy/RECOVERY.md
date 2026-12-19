# Backups, restore and recovery

What exists, what each scenario needs, and what is not covered. Commands run in `deploy/` on the host.

## What holds your data

| Data | Where | Covered by `backup.sh` |
|---|---|---|
| Customers, orders, catalogue, sessions, queue | MySQL, Docker volume `mysql_data` | yes (`mysqldump`) |
| Product images / uploads | Docker volume `laravel_storage`, `storage/app/public` | yes (tar) |
| Secrets (`deploy/.env`) | host file, mode 600 | **no**: keep your own private copy off the server |
| Application code | the two Git repositories and the image registry | not needed |

Docker volumes live on the instance's root disk. **If the instance is terminated and the root volume is deleted with it, the database, uploads and every local backup are gone.** Everything below about off-instance copies exists because of that.

## Backing up

```sh
scripts/backup.sh               # -> ../../backups/eshop-<UTC time>-{db.sql.gz,storage.tar.gz,.sha256}
scripts/backup.sh --label before-experiment
```

- The database dump is consistent without locking the shop (`--single-transaction`) and is checked for its completion marker before it is kept; the archive and dump are checksummed. A failed or truncated backup is deleted, never kept as if it were good.
- The database password is read inside the database container, so it never appears in a process list or output.
- The newest `BACKUP_KEEP` sets (default 14) are kept; older sets, including labelled ones, are removed automatically. Copy anything you want to keep longer elsewhere.
- `deploy.sh` takes a backup automatically before every migration (label `pre-deploy`) unless you pass `--skip-backup`.
- Backup files are mode 600 and contain customer data. Treat them like the database.

Run `scripts/backup.sh` before any manual change to the data, and before stopping the instance for a long time. A cron entry is not installed by default; if you want one: `0 3 * * * cd /opt/cea-hardware-eshop/cea-hardware-eshop-backend/deploy && mkdir -p ../../backups && scripts/backup.sh >> ../../backups/backup.log 2>&1` (crontab on Amazon Linux 2023 requires `sudo dnf install -y cronie && sudo systemctl enable --now crond`).

## Getting a copy off the instance

Pick at least one; a backup that lives only on the machine does not protect against losing the machine.

1. **Pull to your own computer (no AWS cost, no new service).** From your computer, copy the newest set over SSH:
   ```sh
   scp "ec2-user@<current-ip>:/opt/cea-hardware-eshop/backups/eshop-<stamp>*" ./cea-backups/
   ```
   (`rsync -av --ignore-existing` works too.) The instance's security group already allows SSH from your address. Make a habit of doing this before you stop the instance.
2. **Keep the root volume** if the instance is ever terminated: set the volume's *Delete on termination* to **off** and enable termination protection on the instance. A kept volume still counts toward storage usage until you delete it yourself, and it is only useful if you attach it to another instance and copy the data out.
3. **Optional: copy to S3 with `scripts/offsite-backup.sh`.** Not enabled until you set it up, because it adds a service and a small cost (a few cents a month for a portfolio-sized shop; check the current S3 prices and your credit balance first). One-time setup in the AWS console, which this repository never does for you:
   - Create a private bucket in your region with *Block all public access* on and default encryption on.
   - Add a lifecycle rule that expires objects after, say, 30 days so the bucket cannot grow without limit.
   - Create an IAM role for the instance (no access keys on the server) allowing only `s3:PutObject` and `s3:ListBucket` on that bucket, and attach it to the instance:
     ```json
     {"Version":"2012-10-17","Statement":[
       {"Effect":"Allow","Action":"s3:ListBucket","Resource":"arn:aws:s3:::YOUR-BUCKET"},
       {"Effect":"Allow","Action":"s3:PutObject","Resource":"arn:aws:s3:::YOUR-BUCKET/cea-eshop/*"}]}
     ```
   - Put `BACKUP_S3_URI=s3://YOUR-BUCKET/cea-eshop` in `deploy/.env`, then run `scripts/offsite-backup.sh --dry-run` and `scripts/offsite-backup.sh`.
   - To do it nightly, append `&& scripts/offsite-backup.sh` to the cron command above. To restore from S3, download the three files of one set into `BACKUP_DIR` with `aws s3 cp` (the role needs `s3:GetObject` for that, which you can add temporarily) and follow "Restoring".

   The script verifies the checksums before and after the upload. EBS snapshots of the root volume are another option; they also cost money and are not scripted here.

## Restoring

```sh
scripts/restore.sh --db ../../backups/eshop-<stamp>-db.sql.gz \
                   --storage ../../backups/eshop-<stamp>-storage.tar.gz       # dry run: describes what it would do
scripts/restore.sh --db ... --storage ... --yes                               # does it
```

Order of events: verify the files (gzip, archive, checksum, completion marker; refuses damaged files) -> take a safety backup of the *current* state (`pre-restore`, so a wrong restore can itself be undone) -> stop the storefront, gateway, API, queue and scheduler -> drop every table in the shop database and load the dump -> replace the uploaded images (only if `--storage` is given) -> start everything and wait for healthy. Migrations newer than the dump are applied on start.

This **replaces** the current database. Orders placed after the backup are lost. Leave out `--storage` to restore only the database.

### Rebuilding on a new instance

1. Launch and bootstrap a new instance as in [README.md](README.md) (Docker, swapfile, repository, registry login) and put back your private copy of `.env` (the same `DB_PASSWORD` and `MYSQL_ROOT_PASSWORD` are not required, but keep `APP_KEY`).
2. Copy the backup files onto it, `scripts/deploy.sh` once (it creates an empty, migrated database), then run `scripts/restore.sh ... --yes --no-safety-backup`.
3. Verify the new SSH host. For GitHub deployment to a replacement instance,
   update the instance ID in `deploy.yml` and its restricted IAM permissions,
   and attach the SSM instance profile. Starting the same stopped instance
   keeps its instance ID, so no GitHub deployment setting changes.

### Rollback versus restore

`deploy.sh` rolls the **images** back automatically when a release fails its health checks. It cannot undo migrations; see [RELEASES.md](RELEASES.md). If a release changed data in a way the old code cannot read, restore the `pre-deploy` backup of that deployment instead.

## Test your backups

A backup you have never restored is a guess. Before relying on the setup, restore a backup into a throwaway local stack (the local smoke test in [README.md](README.md)) and check that products, a customer account and images are back. The scripts were exercised end to end against disposable data in the build environment, through a stand-in for the Docker calls; they have **not** been run against real containers or on AWS.
