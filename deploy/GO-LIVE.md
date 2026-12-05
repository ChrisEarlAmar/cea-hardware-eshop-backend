# Go-live checklist

Tick items in order. Everything above the line "Only now create AWS resources" costs nothing and uses no AWS credits. Detailed commands live in [README.md](README.md); backups in [RECOVERY.md](RECOVERY.md); versions in [RELEASES.md](RELEASES.md).

Status words used here: **implemented** (code or docs exist), **tested locally** (run on a development machine), **verified on AWS** (run on the real instance; nothing in this repository has reached that state yet). Record your own results in the "Verified on AWS" column at the bottom.

## 1. On your own computer (free)

- [ ] **Docker smoke test.** The Docker images, the compose file and the container health checks have never been run by the author of these files. With Docker Desktop installed, follow "Local smoke test (no AWS)" in the README, then run `scripts/status.sh` and expect "All checks passed." Fix anything that fails here, not on the server.
- [ ] Register a customer, log in, add a product to the cart and reach the checkout page over `http://localhost:8088`.
- [ ] `scripts/backup.sh`, then `scripts/restore.sh` into a throwaway stack (RECOVERY.md, "Test your backups"). A backup you have not restored is a guess.
- [ ] Push both repositories to GitHub, set the repository variable `PUBLISH_IMAGES=true`, push to `main`, and confirm both CI runs publish an image. Keep the frontend package **private**. Put the two tags in `release.env` (RELEASES.md).
- [ ] Decide the open questions before launch:
  - Domain name and HTTPS (needed for real customers and for Stripe's live webhook). Without a domain, treat the site as a demo and enter no real passwords or card data.
  - Real email (README, "Email") or leave `MAIL_MAILER=log` for the demo.
  - Stripe test keys or live keys, or no payments.
  - Off-instance backups: copy to your computer with `scp`, or set up S3 (RECOVERY.md, option 3).

## 2. In the AWS console (still free to read)

- [ ] Confirm the account is on the **Free account plan** and note the credit balance and expiry date. If it is a paid plan, decide the cost first.
- [ ] Create a **budget alert** (Billing, Budgets) with a small monthly amount and an email to you. Nothing in this repository can create it for you, and it is the only thing that tells you if credits are running out.
- [ ] Check which instance types the account allows. The plan assumes `t3.small`.

## Only now create AWS resources

- [ ] One `t3.small`, Amazon Linux 2023, x86_64; one 30 GB **encrypted gp3** root volume; one public IPv4 address. No RDS, NAT gateway, load balancer, Elastic IP or Route 53 zone.
- [ ] Security group: SSH 22 from your IP only, HTTP 80 from anywhere (443 only after TLS is set up). **No rule for 3306 or 8080.**
- [ ] Decide *Delete on termination* for the volume and enable termination protection (RECOVERY.md).
- [ ] If you use S3 backups: private bucket, lifecycle expiry rule, and an instance role that can only write to that bucket.
- [ ] Follow "EC2 bootstrap (one time)" in the README: Docker and Compose, swapfile, clone the backend repository, GHCR login with a read-only token, `scripts/init-env.sh`, then keep an off-server copy of `deploy/.env`.
- [ ] "First install": `scripts/deploy.sh`, `eshop:seed-catalog`, `eshop:create-staff`.
- [ ] `scripts/status.sh` shows "All checks passed." and `curl -i http://<public-ip>/healthz` returns 200 from your own computer.
- [ ] From your computer, confirm `3306` and `8080` are **not** reachable on the public address (for example `nc -vz <public-ip> 3306` should fail or time out).
- [ ] `docker stats --no-stream` after loading a few pages: memory should leave headroom on the 2 GiB host.
- [ ] Run `scripts/backup.sh`, copy the set off the instance, and confirm you can read it.
- [ ] Optional: install cron for the nightly backup and `scripts/status.sh` (RECOVERY.md has the backup line; for status use the same pattern and redirect the output to a log file).

## Every time you stop and start the instance

- [ ] `scripts/backup.sh` and copy it off the instance before stopping.
- [ ] After starting: update the SSH host, the GitHub `DEPLOY_HOST` secret and `DEPLOY_KNOWN_HOSTS` (the IP changes), then `scripts/status.sh`.
- [ ] Stopping the instance stops compute charges only. The volume, snapshots and (while allocated) the public IPv4 address are still charged. Check the Billing page after the first week.

## Verified on AWS (fill in)

| Check | Date | Result |
|---|---|---|
| Free plan and credits confirmed | | |
| First install on a fresh instance | | |
| 3306 and 8080 unreachable from the internet | | |
| Backup copied off the instance and restored elsewhere | | |
| Stop and start cycle, site healthy afterwards | | |
| HTTPS with a real certificate (if used) | | |
| Real email delivered (if used) | | |
| Stripe test payment and webhook (if used) | | |
