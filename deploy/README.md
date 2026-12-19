# CEA Hardware Eshop deployment

This directory is the shared deployment layer for two separate repositories: the Laravel API (this repository) and the Next.js storefront (`cea-hardware-eshop-next`). It runs on one host as seven containers, and **only the Nginx gateway publishes a port**.

| Service | What it is | Memory cap |
|---|---|---|
| `gateway` | Nginx. Public :80 (and :443 with the TLS override). Internal :8080 is the Next.js to Laravel listener and is never published | 64 MiB |
| `frontend` | Next.js standalone server | 512 MiB |
| `api` | Laravel on PHP-FPM (4 workers max) | 640 MiB |
| `queue` | `queue:work`: order/notification mail is queued | 256 MiB |
| `scheduler` | `schedule:work`: hourly abandoned-cart reminders | 192 MiB |
| `db` | MySQL 8.4, tuned for a 2 GiB host, never published | 640 MiB |
| `migrate` | One-shot: waits for the database, runs `migrate --force`, exits | 256 MiB |

The caps are ceilings, not reservations, and they add up to a little more than 2 GiB on purpose (the one-shot job and idle workers rarely use theirs). Real usage under Docker has not been measured yet: after the first deploy, watch `docker stats --no-stream` and use the swapfile below as a safety net.

Related documents: [RELEASES.md](RELEASES.md) (what is deployed, version compatibility, rollback limits) and [RECOVERY.md](RECOVERY.md) (backups, restore, losing the instance).

## How a request flows

- Browsers talk only to the gateway. `/` goes to Next.js; `/storage/...` (product images) is served by Nginx from the shared storage volume; `/api/stripe/webhook` goes straight to Laravel (it needs the raw body).
- Next.js calls Laravel server-side through `http://gateway:8080`. The browser never calls Laravel, so Laravel's CORS and CSRF settings do not apply to the storefront. Authentication is a Sanctum bearer token that Next.js keeps in an `HttpOnly` cookie on its own origin.
- The gateway overwrites `X-Forwarded-For`/`-Proto`/`-Host` with what it actually saw. Next.js forwards the visitor's address to Laravel so rate limits apply per visitor, and Laravel only trusts forwarded headers from private network ranges (`TRUSTED_PROXIES`).
- The login cookie is marked `Secure` automatically when the request arrived over HTTPS and is left off over plain HTTP (otherwise browsers silently drop it and nobody can log in). Override with `AUTH_COOKIE_SECURE=true|false` only if you terminate TLS somewhere unusual.
- Product image URLs are stored and emitted as `/storage/...` (`PUBLIC_DISK_URL`), so they keep working when the public IP changes.

## Local smoke test (no AWS)

Both repositories must be sibling folders. From this directory:

```sh
scripts/init-env.sh                     # creates .env with fresh secrets, mode 600
HTTP_PORT=8088 scripts/dc -f docker-compose.yml -f docker-compose.build.yml up --build -d
scripts/dc ps                           # wait until everything is healthy
scripts/artisan eshop:seed-catalog      # sample catalogue (downloads placeholder images)
scripts/artisan eshop:create-staff you@example.org "Your Name"
curl -i http://localhost:8088/healthz   # the storefront process
curl -i http://localhost:8088/health    # page proving Next.js can reach Laravel
scripts/dc exec gateway wget -qO- http://127.0.0.1:8080/api/health   # Laravel itself (internal-only listener)
```

Open `http://localhost:8088`. `scripts/dc down` keeps your data; `scripts/dc down --volumes` deletes the database and uploads. The build override builds on your machine; do not use it on the 2 GiB server.

## AWS gate: verify before creating anything

The zero-out-of-pocket path is available only if the AWS console confirms that the account is eligible for the **Free account plan**. New accounts receive $100 in credits and can earn up to $100 more; the Free account plan closes after six months or when credits are exhausted, and does not bill you unless you upgrade. Existing accounts and paid-plan accounts need a separate cost decision first. Confirm the actual plan, credit balance, expiration date, and which EC2 instance types the console allows before provisioning. AWS documents the [Free account plan](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html) and [usage tracking](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/tracking-free-tier-usage.html).

Use exactly one x86 EC2 instance (`t3.small`, Amazon Linux 2023), one encrypted 30 GB gp3 root volume, and one public IPv4 address. Do **not** create an RDS database, NAT gateway, load balancer, Elastic IP, Route 53 hosted zone, or paid support plan. A `t3.small` costs more per hour than a `t3.micro`, and a public IPv4 address is billed hourly; read the current figures for your region in the console and AWS's [EC2 T3](https://aws.amazon.com/ec2/instance-types/t3/), [EBS](https://aws.amazon.com/ebs/pricing/) and [public IPv4](https://aws.amazon.com/vpc/pricing/) pages. **Stop the instance when you are not using it**; a stopped instance does not accrue compute charges, but its volume and any snapshots still count. This is a small portfolio environment, not production e-commerce infrastructure.

## EC2 bootstrap (one time)

1. Launch the instance. Security group: SSH (22) from your current IP only, HTTP (80) from anywhere. **No rule for 3306 or 8080.** In the volume settings, make sure *Delete on termination* is set the way you want it (see [RECOVERY.md](RECOVERY.md); the safer choice is off) and consider enabling termination protection.
2. Install Docker, the Compose plugin and git (Amazon Linux 2023):
   ```sh
   sudo dnf install -y docker git
   sudo systemctl enable --now docker
   sudo usermod -aG docker ec2-user      # log out and back in afterwards
   # Compose plugin: take the current x86_64 release from https://github.com/docker/compose/releases
   sudo mkdir -p /usr/local/lib/docker/cli-plugins
   sudo curl -SL https://github.com/docker/compose/releases/download/<version>/docker-compose-linux-x86_64 \
        -o /usr/local/lib/docker/cli-plugins/docker-compose
   sudo chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
   docker compose version
   ```
3. Add a 2 GiB swapfile (the host has 2 GiB of RAM and no swap by default):
   ```sh
   sudo dd if=/dev/zero of=/swapfile bs=128M count=16 status=progress
   sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
   echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
   ```
4. Clone **this repository only** (it is public, and the images come from the registry, so the host does not need the frontend source):
   ```sh
   sudo install -d -o ec2-user -g ec2-user /opt/cea-hardware-eshop
   git clone https://github.com/chrisearlamar/cea-hardware-eshop-backend.git /opt/cea-hardware-eshop/cea-hardware-eshop-backend
   ```
   The deployment workflow and the scripts' calls to each other do not depend on Git having kept the executable bit. To run them directly as `scripts/...` (as the commands below do), run `chmod +x deploy/scripts/*` once.
5. Let the host pull images from GitHub Container Registry. The frontend image contains your private source, so keep its package private and log in with a **read-only** token (a classic personal access token with only `read:packages`). Type it when prompted so it stays out of shell history:
   ```sh
   read -rs GHCR_TOKEN && echo "$GHCR_TOKEN" | docker login ghcr.io -u <your-github-user> --password-stdin; unset GHCR_TOKEN
   ```
6. Create the environment file, then edit it:
   ```sh
   cd /opt/cea-hardware-eshop/cea-hardware-eshop-backend/deploy
   scripts/init-env.sh        # generates APP_KEY, DB_PASSWORD, MYSQL_ROOT_PASSWORD; prints none of them
   nano .env                  # mail and Stripe values only if you need them
   ```
   Keep a private copy of `.env` somewhere off the server; backups do not contain it. Never commit it.
7. Run the first deployment (see "First install" below). Images are never built on this host.

## Publishing images (CI)

Each repository's CI runs its checks and builds its image on every push and pull request. It **publishes** an image to `ghcr.io/<owner>/<repo>:sha-<full commit SHA>` only on a push to `main` and only when the repository variable `PUBLISH_IMAGES` is `true`. Nothing is published until you set it. The frontend build also needs the repository variable `NEXT_PUBLIC_STRIPE_PUBLISHABLE_KEY` if you test payments (a publishable key is public by design; never put a secret key in any build argument).

After the first successful publish from both repositories, record the two tags in [`release.env`](release.env) and commit that change. Which versions run together is decided by that file; see [RELEASES.md](RELEASES.md).

For a first demo before registry credentials are configured, transfer the tested
images with `docker save`, copy the archive over SSH, and import it on EC2 with
`docker load`. Keep their original `sha-<commit>` tags and set the matching pair
in `release.env`. Run `bash scripts/deploy.sh --local-images` to use those loaded
application images with the usual migration, backup and health checks. MySQL
and Nginx still come from their public image repositories. A normal deployment
without this flag continues to pull the application images from the registry.

## First install

On a new, empty database. These steps are explicit on purpose: **the stack never seeds data when it starts.**

```sh
cd /opt/cea-hardware-eshop/cea-hardware-eshop-backend/deploy
scripts/deploy.sh                       # pulls images, migrates, starts, waits for healthy, smoke checks
scripts/artisan eshop:seed-catalog      # catalogue (categories, products, images). Safe to repeat: does nothing if a catalogue exists
scripts/artisan eshop:create-staff owner@example.org "Owner Name"   # prompts for a password (min. 12 chars); refuses to touch an existing account
```

- `eshop:seed-catalog` downloads placeholder product images from the internet at that moment. If that fails, products are still created without images and the command says so; fix connectivity and the images can be added later.
- Customers register through the storefront. Demo accounts and sample orders are never part of a deployment: the compose file does not pass the demo variables to the containers, and `DatabaseSeeder` refuses to run if any user exists or if the environment is production without `ALLOW_DEMO_SEED`.
- Every other start (`deploy.sh`, a reboot, `docker compose up`) only runs migrations. Never run `migrate:fresh`, `db:wipe`, `migrate:rollback` or `db:seed` against this database.

## Every start of a stopped instance

The public IPv4 address changes each time the instance is stopped and started. The application does not care (image URLs are relative and the site works on whatever host it is reached on). What does change:

1. For manual SSH, use the new address and verify it against the host key you trust. GitHub deployment targets the instance ID through Systems Manager, so it needs no public-IP or SSH-secret update.
2. Containers restart by themselves (`restart: unless-stopped`) once Docker starts; check with `scripts/dc ps`.
3. Optional settings that embed the address: `SITE_URL` (canonical URLs, sitemap) and `FRONTEND_URL` (links in password-reset emails). Leave `SITE_URL` unset while the address is temporary; the storefront then derives it from the request. If you send real emails, update `FRONTEND_URL` in `.env` and recreate the API containers: `scripts/dc up -d api queue scheduler`.

## HTTPS (optional, needs a domain you control)

The default deployment is HTTP on the public IP. Do not enter real customer passwords or payment details over it. For anything beyond a demo:

1. Point a DNS name at the instance and obtain a certificate (for example with certbot's webroot mode, using the `/.well-known/acme-challenge/` location the TLS config already serves).
2. Set `TLS_CERT_DIR` (a folder containing `fullchain.pem` and `privkey.pem`) and start the gateway with the override:
   `scripts/dc -f docker-compose.yml -f docker-compose.tls.yml up -d gateway` and open port 443 in the security group.
3. Set `SITE_URL=https://your-domain` and `FRONTEND_URL`/`APP_URL` accordingly, recreate the containers, and point Stripe at `https://your-domain/api/stripe/webhook`.
4. After certificate renewal: `scripts/dc exec gateway nginx -s reload`.

The TLS configuration redirects HTTP to HTTPS, adds HSTS, and the login cookie becomes `Secure` automatically. It has not been exercised against a real certificate or on AWS.

## GitHub Actions deployment

**Current account restriction (2026-12-19):** the IAM Identity Providers page
shows "Feature unavailable" and requires advanced features. The GitHub OIDC
provider and GitHub deployment role have **not** been created. AWS documents
that [activating advanced features](https://docs.aws.amazon.com/accounts/latest/reference/activate-advanced-features.html)
requires an account upgrade and removes project spend limits. Do not activate
it for this demo. Keep `DEPLOY_ENABLED=false`; the workflow below is prepared,
but cannot deploy from GitHub on the current account configuration.

The EC2 role/instance profile `cea-eshop-ec2-ssm` was created with only
`AmazonSSMManagedInstanceCore` and attached to the existing instance. After
restarting the agent, its log confirmed instance-profile credentials were
available. That does not establish a working GitHub-to-AWS connection.

Deployment is a manual workflow in this repository (`Deploy to EC2`,
[deploy.yml](../.github/workflows/deploy.yml)). It uses GitHub OIDC for temporary
AWS credentials and Systems Manager Run Command for the existing instance.
GitHub stores no AWS access key or SSH private key. The frontend workflow
only builds and publishes its image.

The `production` GitHub environment allows only `main` and requires approval
from the repository owner. `DEPLOY_ENABLED=false` keeps deployment inactive
until the setup below is finished. The controller refuses an offline or
unmanaged instance; it does not start EC2 or create resources. On the host it
holds the deployment/backup lock across checkout and deployment, rejects a
dirty checkout, and checks that the selected commit belongs to `origin/main`.
It reports the actual SSM command result, including migration/health failures.

### One-time activation

1. Check GitHub billing and confirm that Actions and Packages usage beyond the
   included allowances is blocked. The private frontend consumes the account's included
   compute allowance. Then set `PUBLISH_IMAGES=true` in both repositories.
   CI supports a manual run from `main` as well as pushes and pull requests;
   publishing happens only for `main` pushes or manual runs with that flag.
   Keep the frontend GHCR package private.
2. Confirm that the AWS Free plan permits Systems Manager. Run Command has no
   additional charge for EC2 nodes, but the running EC2 host still consumes
   credits. Do not upgrade the account, enable paid management features or
   create network endpoints just to enable deployment.
3. Create the GitHub OIDC provider in IAM with URL
   `https://token.actions.githubusercontent.com` and audience
   `sts.amazonaws.com`, reusing it if it already exists.
4. Reuse role/instance profile `cea-eshop-ec2-ssm`, or create it when rebuilding using
   [ec2-trust.json](aws/ec2-trust.json). Attach only the AWS-managed
   `AmazonSSMManagedInstanceCore` policy and attach the profile to
   `i-0f6ca8c3f30df43e7`. The SSM agent is already installed and enabled.
5. Create role `cea-eshop-github-deploy` using
   [github-trust.json](aws/github-trust.json) and inline permissions from
   [github-permissions.json](aws/github-permissions.json). The trust uses this
   repository's verified immutable owner/repository IDs and the `production`
   environment. It permits shell commands only on the existing Sydney
   instance, plus regional node/command-status reads. It grants no ability to
   start, stop or terminate EC2, change network rules or create resources.
6. On EC2, log in to GHCR as `ec2-user` with a dedicated classic token with
   only `read:packages` and a short expiry. Use `docker login --password-stdin`
   without placing the token on a command line. Keep Docker's credential file
   private (`chmod 600 ~/.docker/config.json`), and never put this token into
   source control, application `.env`, workflow inputs or SSM commands. Each
   CI workflow publishes with its own built-in `GITHUB_TOKEN`.
7. Set backend variable `DEPLOY_ROLE_ARN` to
   `arn:aws:iam::050670421137:role/cea-eshop-github-deploy`. Reconcile the
   deployment files copied during the first manual install with the committed
   versions; the host controller deliberately refuses local changes. Once
   both release images exist in GHCR and the node is online in Systems
   Manager, set `DEPLOY_ENABLED=true` and test a release.

The checked-in IAM JSON files describe access to grant; adding them to Git
does not create roles or grant AWS access. Creating the provider/roles and
configuring the server's registry login remain separate activation steps.

### Shipping an update

Push application changes to their own repository and wait for its CI checks
and image publishing to pass. In the backend repository, commit the selected
API and frontend tags together in `deploy/release.env`. The image-producing
commit and this release-manifest commit are normally different.

**On the current account:** use your existing SSH connection for the release
step. After registry login and the one-time host checkout reconciliation
described above, run this from the backend repository in local PowerShell
(replace all three placeholders; the SHA is the pushed backend commit that
contains the selected release manifest):

```powershell
$releaseCommands = python deploy/scripts/deploy_ssm.py --print-commands '<full-backend-release-commit-sha>'
if ($LASTEXITCODE -ne 0) { throw 'Invalid release; nothing was sent to EC2.' }
$releaseCommands | ssh -i '<private-key-path>' -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=C:/Users/chris.amar/.ssh/cea-eshop-known-hosts ec2-user@<verified-current-public-ip> 'sudo bash -s'
if ($LASTEXITCODE -ne 0) { throw 'Release failed; inspect the output before retrying.' }
```

This prints only the validated release script into SSH, without using AWS
credentials. It uses the same clean-checkout, main-ancestry, deployment lock,
backup, migration and health checks as the prepared SSM workflow. Confirm the
host key through your trusted connection before using a changed address;
never switch off host-key checks to make a release work.

**If OIDC becomes available under an approved account/cost decision:** run `Deploy
to EC2` from `main`, approve the `production` job, and wait for its result.
The host pulls the selected images, backs up data, migrates and checks health.
Releasing a frontend change does not require rebuilding it on EC2.

If the workflow times out, check its SSM command ID before retrying: the remote
command may still be running. A failed deployment's image rollback does not
undo database migrations; follow [RELEASES.md](RELEASES.md).

## Everyday operations

All commands run in `deploy/` on the host.

| Task | Command |
|---|---|
| Status / health (containers, endpoints, disk, backup age) | `scripts/status.sh` (exit 1 on any problem); raw view: `scripts/dc ps` |
| Logs (rotated at 10 MB x 3 per service) | `scripts/dc logs --tail=100 -f api` |
| Laravel command | `scripts/artisan about` |
| Backup now | `scripts/backup.sh` (see [RECOVERY.md](RECOVERY.md)) |
| Copy newest backup to S3 (optional, needs setup) | `scripts/offsite-backup.sh` |
| Memory / CPU | `docker stats --no-stream` |
| Failed queued jobs | `scripts/artisan queue:failed` |
| Which release is running | `cat .deployed-release` |

Health endpoints: `/healthz` (the storefront process only) and the `/health` page (proves Next.js can reach Laravel) are public. Laravel's own `/api/health` is deliberately reachable only on the internal listener: `scripts/dc exec gateway wget -qO- http://127.0.0.1:8080/api/health`.

## Email

By default `MAIL_MAILER=log`: password-reset and order emails are written to the Laravel log and **nothing is sent**. To send real mail with Amazon SES (SMTP interface, no code change):

1. In the SES console, verify the sender domain or address, and request production access (new accounts start in the sandbox, where you can only send to verified addresses).
2. Create SMTP credentials there. They are an SMTP username and password, not your AWS access keys.
3. Set `MAIL_MAILER=smtp`, `MAIL_HOST=email-smtp.<region>.amazonaws.com`, `MAIL_PORT=587`, `MAIL_USERNAME`, `MAIL_PASSWORD` and `MAIL_FROM_ADDRESS` in `deploy/.env`, then `scripts/dc up -d api queue scheduler` (the queue worker sends mail, so it must be recreated too).
4. Request a password reset for a test account and check `scripts/dc logs --tail=50 queue` for errors.

Outbound SMTP on port 25 is throttled on EC2; use 587 or 465. Any other SMTP provider works the same way. This has not been tried against SES.

## Settings you may want to change

| Setting (`.env`) | Default | Notes |
|---|---|---|
| `API_RATE_LIMIT_PER_MINUTE` | 240 | General API limit per visitor. One page view makes about 6 API calls; the application's own default (60) allows only ~10 page views a minute per visitor. Login, registration and password-reset keep their own limit (10/min per email and address). |
| `TRUSTED_PROXIES` | private ranges | Comma-separated addresses/CIDRs whose forwarded headers Laravel believes. Leave as is unless you add a proxy outside Docker. |
| `AUTH_COOKIE_SECURE` | automatic | See above. |
| `SITE_URL` | unset | Public base URL for canonical links and the sitemap. |
| `BACKUP_DIR`, `BACKUP_KEEP` | `../../backups`, 14 | Where local backups go and how many sets are kept. |
| `BACKUP_S3_URI` | unset | Bucket and prefix for `scripts/offsite-backup.sh`. See RECOVERY.md. |
| `MAIL_*` | `log` | See "Email" below. |

Before the first real launch, work through [GO-LIVE.md](GO-LIVE.md).

## Known limitations

- The storefront bundles its fonts and licenses in source. Its Docker compilation step now runs without networking; dependency installation still needs registry access.
- The frontend workflow's existing lint step remains advisory (`continue-on-error: true`); its known React hook lint errors are outside these deployment changes. A green workflow does not establish that frontend lint is clean.
- When Laravel answers 429 or 5xx while a page is rendering, the visitor sees Next.js's error page (the underlying error is in `scripts/dc logs frontend`). That behaviour predates this deployment work and was left as is.
- Laravel keeps the database queue and cache in MySQL; there is no Redis. That is deliberate for a 2 GiB host.

## Verification status

Checked on 2026-12-19:

- **Tested locally:** both production image builds; the complete Compose stack with MySQL 8.4; migrations and container health checks; 98 seeded products; registration, login and HttpOnly cookies over HTTP; guest-cart additions with product names and links; the previously failing anchor/sealant pages. Restarting all six running services preserved the products and customer record. A clean backend test snapshot passed 400 tests with 1,177 assertions after the CI environment preparation step. The deployment controller passed nine tests, generated remote shell passed `bash -n`, IAM JSON parsed, and both repositories' workflows passed actionlint 1.7.12 (ShellCheck/Pyflakes integrations disabled).
- **Verified on AWS:** the existing Sydney `t3.small` resumed on the Free plan; Docker, Compose and 2 GiB swap installed; the pinned images loaded over SSH; the deployment script's `--local-images` path completed migrations and health checks. Public HTTP pages and health endpoints responded; ports 3306, 8080, 3000 and 9000 were unreachable from the deployment computer. Database and uploads use persistent volumes. Subsequent catalog and backup checks are recorded in [GO-LIVE.md](GO-LIVE.md).
- **GitHub settings verified:** the backend `production` environment requires the owner's approval and allows only `main`; `DEPLOY_ENABLED=false`. Before the first CI runs, GitHub Free billing showed $0 billable Actions usage and $0.52 of $12 included compute consumed. Account-wide $0 Actions and Packages budgets showed usage blocked beyond the budgets. Both repositories now have `PUBLISH_IMAGES=true`; publishing uses each workflow's built-in token.
- **GitHub backend CI verified:** [run 50433426783](https://github.com/ChrisEarlAmar/cea-hardware-eshop-backend/actions/runs/50433426783) passed all 400 PHP tests (1,177 assertions), nine deployment-controller tests, the MySQL 8.4 first-install check, and image publication for `1d737c287f896d0a88f55e23b1a2c8d2a09a9e1e`.
- **GitHub frontend CI verified:** [run 50434767076](https://github.com/ChrisEarlAmar/cea-hardware-eshop-next/actions/runs/50434767076) passed verification and image publication for `dfb3f3463231af291747ca7b349acd7466f85986`. The GHCR package was checked in Brave and is **private**. The first image build hit an upstream Google Fonts parsing failure; this fix bundles the existing fonts with their licenses. Docker compilation passed with `--network=none`, and a non-root production container served all five WOFF2 assets and `/healthz` successfully.
- **Prepared, not deployed:** `release.env` now pins the two published GitHub images above. EC2's `.deployed-release` still records the first manually loaded pair (`cc69206` / `ae55751`). Public `/healthz` and `/health` returned 200 after the CI setup; no registry-based release was performed.
- **Still pending:** private image pull authentication on EC2, reconciling the five deployment files copied to the host during the manual install, and exercising a registry-based release. GitHub OIDC deployment is blocked by the account restriction above. Also pending: a restore into a separate real Docker stack, a complete EC2 stop/start test after installation, and browser interaction checks of the AWS site. The automated browser preview was blocked, so HTTP/form tests do not establish full client-side UI coverage. Real TLS, delivered email and payments remain outside this first demo.
