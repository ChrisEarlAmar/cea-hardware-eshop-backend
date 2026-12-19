# Go-live checklist

Tick items in order. Everything above the line "Only now create AWS resources" costs nothing and uses no AWS credits. Detailed commands live in [README.md](README.md); backups in [RECOVERY.md](RECOVERY.md); versions in [RELEASES.md](RELEASES.md).

Status words used here: **implemented** (code or docs exist), **tested locally** (run on a development machine), **verified on AWS** (run on the real instance). Results from the first demo deployment are recorded below.

## Demo deployment: 2026-12-19

The existing Sydney instance `i-0f6ca8c3f30df43e7` serves the demo at
`http://54.206.126.193`. This address changes after an EC2 stop/start.
The application images came from the tested local builds and were loaded over
SSH; `scripts/deploy.sh --local-images` installed the pinned release. GHCR
publishing and the GitHub deployment connection remain disabled.

Verified: all six running containers healthy; migrations completed; 14
categories, 98 products and 294 gallery images seeded; public registration,
login and guest-cart additions passed HTTP/form checks; the concrete-anchor,
chemical-anchor and polyurethane-sealant pages returned 200. The product image
endpoint returned `image/png`. The local stack also preserved its catalog and
test customer after restarting every running service.

`scripts/backup.sh --label first-demo` completed, and `scripts/status.sh`
reported "All checks passed." The database, uploads and checksum files were
copied off the instance; their checksums, SQL completion marker and image
archive were checked locally. The server environment file has a separate
private local backup. A full restore into another stack is still pending.

Mail remains log-only and payment credentials are empty. Staff-account setup
awaits the owner's chosen email. The automated browser preview was blocked,
so client-side browser interaction coverage is incomplete. No GitHub settings
were changed by this first deployment. CI/CD setup follows separately.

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
- [ ] After starting: update the manual SSH address and verify the host key, then run `scripts/status.sh`. The GitHub deployment uses the stable instance ID through Systems Manager.
- [ ] Stopping the instance stops compute charges only. The volume, snapshots and (while allocated) the public IPv4 address are still charged. Check the Billing page after the first week.

## Verified on AWS (fill in)

| Check | Date | Result |
|---|---|---|
| Free plan and credits confirmed | 2026-12-19 | Free plan; $98.76 credits and 166 days remaining before startup |
| GitHub deployment access | 2026-12-19 | EC2 SSM role attached; agent acquired role credentials. OIDC provider blocked by advanced-feature restriction; no upgrade and no GitHub deployment role created. Deployment remains disabled. |
| CI image publishing | 2026-12-19 | Backend and frontend verification/build/publish passed. Frontend package verified private; new image pair pinned as a candidate, not deployed. See README for run links. |
| First install on a fresh instance | 2026-12-19 | Existing clean host bootstrapped; migrations, catalog and service health passed; staff account pending |
| 3306 and 8080 unreachable from the internet | 2026-12-19 | Confirmed from deployment computer; 3000 and 9000 also unreachable |
| Backup copied off the instance and restored elsewhere | 2026-12-19 | Copy, checksums and archive checks passed; full restore pending |
| Stop and start cycle, site healthy afterwards | | |
| HTTPS with a real certificate (if used) | | |
| Real email delivered (if used) | | |
| Stripe test payment and webhook (if used) | | |
