# Releases and version compatibility

The storefront and the API live in separate repositories but are deployed as one unit. This file says what "a release" is and how to keep the two sides compatible.

## What a release is

A release is **one commit of this repository** whose [`release.env`](release.env) names two container images:

```
API_TAG=sha-<full commit SHA of cea-hardware-eshop-backend>
WEB_TAG=sha-<full commit SHA of cea-hardware-eshop-next>
```

CI in each repository builds an image tagged with its own commit SHA (and publishes it when `PUBLISH_IMAGES=true`, see [README.md](README.md)). Nothing deploys "latest", and nothing is built on the server. Because both tags are committed together, the pair that runs in production is always a pair someone reviewed.

`deploy.sh` refuses to run while a tag is still `unset` or malformed, and records what it deployed in `deploy/.deployed-release` on the host.

## Shipping a change

1. Merge the change in its own repository. Wait for CI to pass and publish the image; note the commit SHA (the tag is `sha-` plus the full 40 characters).
2. In this repository, edit `release.env` with the new tag(s), commit, and merge. A change that needs both sides gets both tags in the same commit.
3. Release that backend commit using the guarded SSH command in [README.md](README.md#shipping-an-update). GitHub's `Deploy to EC2` workflow remains disabled: the current AWS account blocks the OIDC provider behind advanced features. If that account restriction is resolved under a separately approved cost decision, the prepared workflow can perform the same release through Systems Manager.

## Order and compatibility rules

During a deployment the database migrates first, then the new API and storefront replace the old ones. For a moment, and permanently if a deployment rolls back, old code runs against new data. Therefore:

- **Migrations must be additive** while a release can still be rolled back: add tables, add nullable or defaulted columns, add indexes. Do not drop or rename a column or table, or tighten a constraint, in the same release that stops using it. Do that in a later release, after the previous one is no longer a rollback target.
- **API changes must be backward compatible for one release.** Adding fields or endpoints is safe. Removing or renaming a field the storefront reads is a breaking change: ship the API that supports both shapes first, then the storefront, then remove the old shape.
- **Storefront changes that need a new API field** go in the release *after* the API that provides it, or in the same `release.env` commit (the API starts before the storefront is replaced, and the new storefront image only becomes live once the stack is healthy).
- The storefront treats the API's JSON as a contract it does not version. If you must break it, treat that as a coordinated two-step release, not a single push.

## Rollback

`deploy.sh` automatically puts the **previous image tags** back if the new release does not become healthy (use `--no-rollback` to disable that). To roll back by hand, put the previous tags in `release.env` (or `git checkout` the previous release commit) and run `scripts/deploy.sh`.

**Rollback changes images, never data.** Migrations that already ran stay applied. This is why the additive rule above matters. If a release shipped a destructive migration, or wrote bad data, an image rollback is not enough: restore the "pre-deploy" backup that `deploy.sh` took just before migrating (see [RECOVERY.md](RECOVERY.md)). That also discards everything customers did after that backup, so the decision is yours and should be made deliberately.

## Prepared release (not deployed)

`release.env` selects the first GitHub-published pair: API `1d737c2` and
storefront `dfb3f34` (full `sha-` tags are in the manifest). The storefront
package was verified private. CI evidence and the remaining registry-login
and host-checkout setup are recorded in [README.md](README.md#verification-status).
This candidate has not been applied to EC2. Its running release remains the
first entry below until a deployment updates the host's `.deployed-release`.

## Release log

Add a line for each production release (newest first).

| Date | API tag | Storefront tag | Notes (migrations? breaking change?) |
|---|---|---|---|
| 2026-12-19 | sha-cc6920695e1ef90307a7c8ec9a46a80dd533341e | sha-ae5575114c9727d71a5a69f5ff2de2ce6b6df90d | First EC2 demo; images loaded over SSH; initial migrations and catalog seeded; HTTP/form smoke checks and first backup passed. No live payments or delivered mail. |
