# Wiki.js spike: no egress, TLS to Postgres, HA mode (Issue #7)

**Date:** 2026-12-07 · **Image:** `requarks/wiki:2.5.315`, linux/arm64 `sha256:024eb003…acacca` (pinned in the Makefile) · **Reproduce:** `./scripts/wikijs-spike/run.sh` (Docker/Colima, about 3 minutes, no AWS)

**Verdict:** the pinned image runs on Fargate as designed: no internet egress, a certificate-verified TLS connection to Postgres 16, and 2+ tasks with `HA_ACTIVE=true`. Its own Node `pg` driver can run the DB bootstrap, so the Lambda can go. Two decisions came out of it, both accepted: offline mode is set by a `settings` row, and setup mode on an empty DB is handled by never sending traffic before DMS has loaded legacy's data (see "Decisions").

## Setup
Local Docker, every container on an `internal` network (no route out). `graph.requarks.io` resolves to a sink that accepts TCP on 443 and never answers: worse than the app security group, which drops the packets. Postgres 16 accepts `hostssl` only (like RDS with `rds.force_ssl=1`), with a server cert from a private CA for host `db`. The master role is not a superuser and has CREATEROLE + CREATEDB, as on RDS. The script fails unless every check below holds.

## Results
| Check | Result |
|---|---|
| Egress from the network | `graph.requarks.io`, `example.com` and Docker Hub all time out |
| `db-bootstrap.js` with the wrong CA | Refused: `unable to verify the first certificate` |
| `db-bootstrap.js`, run 1 and run 2 | Run 1 `role_created: true`, run 2 `false`; owner `wikijs`, `app_login_tls: true` |
| First boot on an empty DB | Setup mode. **`/healthz` returns 200 with the setup page HTML** (the setup app answers every path) |
| Setup finished (`POST /finalize`) | Healthy (`{"ok":true}`) about 2 s later; 2nd instance healthy 2 s after start |
| HA on: edit on one instance, read on the other | New content served after 20–50 ms, both directions; logs show `Received event deletePageFromCache` |
| HA off (control) | The other instance serves the **old** page for the whole 15 s window (its render cache in `/wiki/data/cache` is never invalidated) |
| Online mode, no egress | `syncGraphLocales` and `syncGraphUpdates` fail after about 10 s (`fetch failed`), at boot and then daily. Logged as errors; nothing crashes, pages keep working |
| Offline mode (DB `settings` row `offline = {"v": true}`) | Both jobs skipped at boot (`Skipping job … offline mode is enabled`) |
| Memory at idle | 230–265 MiB per instance; each render also forks a short-lived `[JOB]` Node process |

## Facts from the image (source in `/wiki/server`)
- **Config** comes from `/wiki/config.yml` with `$(ENV)` placeholders: `DB_*`, `DB_SSL`, `HA_ACTIVE`, `LOG_LEVEL`, `LOG_FORMAT`. There is **no placeholder for `offline`**. DB `settings` rows override the file (`core/config.js`, `loadFromDb`).
- **TLS:** `DB_SSL_CA` takes the base64 body of **one** CA certificate and connects with `rejectUnauthorized: true`, so the chain and the hostname are verified (`core/db.js`). `DB_SSL=true` without it would use Node's default CA store, which doesn't include the RDS CAs.
- **HA** (`HA_ACTIVE=true`) uses Postgres LISTEN/NOTIFY (`pg-pubsub`): one extra long-lived connection per task, on the same TLS settings.
- **Health:** `GET /healthz` returns 503 only if the DB pool has no free and no used connections. There's no Docker `HEALTHCHECK` in the image.
- **Image:** multi-arch (amd64, arm64), Node 24.21, runs as user `node`, listens on 3000, declares `VOLUME /wiki/data/content`. `pg` 8.16.3 sits in `/wiki/node_modules`, so `node -e <script>` run from `/wiki` can use it.
- Only `graph.requarks.io` (the two jobs above, and the admin "contribute" page) and Let's Encrypt (off: `SSL_ACTIVE` is unset) make outbound calls. Telemetry is off unless turned on in setup. The setup wizard installs the `en` locale from bundled data, without network access.

## What this means for the compute layer
1. **Task definition:** `HA_ACTIVE=true` always (required when `min_tasks` is 2). `DB_SSL_CA` = the body of the us-west-2 root of the instance's CA. Pin `ca_cert_identifier` (for example `rds-ca-rsa2048-g1`) on `aws_db_instance` so the two can't drift. It's a public certificate, so it can be a plain env var. `DB_USER`/`DB_PASS` come from the app secret through ECS `secrets`.
2. **Platform:** `runtimePlatform` ARM64 (the image supports it; Fargate ARM is about 20% cheaper). Size: **0.5 vCPU / 1 GiB** (about $0.02/hr per task on ARM). That leaves room for the render child processes and for CPU target tracking at 60%. 0.25 vCPU would be pinned by first-boot migrations and renders.
3. **Health check:** ALB on `/healthz`, matcher 200, with a 60 s grace period. It passes in setup mode too, so first boot won't crash-loop. But a healthy target doesn't prove setup is done.
4. **db-bootstrap as a one-off task:** proven with the image's `pg`. `infra/target/data/db-bootstrap.js` is the port of the Lambda. ECS injects the master and app secrets as env vars, so the script makes no AWS calls.

## Decisions (accepted by Jason, 2026-12-07)
- **Offline mode: option (a) accepted.** The image can't turn it on from env, and the setting has to be a `settings` row that exists only after Wiki.js creates its schema. DMS (#9, `TRUNCATE_BEFORE_LOAD`) then replaces that table with legacy's copy. Options:
  - **(a) Chosen:** the post-load SQL in #9 (next to the sequence reset) upserts `offline = {"v": true}`, and db-bootstrap also upserts it when the `settings` table exists. Tasks pick it up at their next start.
  - (b) Build a derived image whose `config.yml` sets `offline: true`. This turns "mirror" into "build", so ECR no longer holds the exact upstream digest.
  - (c) Leave it online: two failed jobs per task at boot and then daily, logged as errors (an alarm on error logs would need to ignore them).
- **Setup mode is exposed on an empty DB: accepted.** `/healthz` stays the health check (200 in setup mode too); the guard is that the target takes no traffic until DMS has loaded legacy's data. Whoever reaches the setup page first creates the admin. In #7 only CloudFront plus the secret header can reach the ALB, and CloudFront arrives in #8, so this is safe for now. The #9 order (start once → scale to 0 → DMS) already does that, as long as the CloudFront record keeps weight 0 until the cutover.

## ECR scan of the mirrored image (2026-12-07)
Basic scan on push: **9 critical, 40 high**, 11 medium, 2 low. All the critical findings are Alpine OS packages in the upstream base image: curl 8.22.0-r0 (7 CVEs), zlib 1.3.2-r0, brotli 1.2.0-r1. Wiki.js doesn't run curl, and Node bundles its own zlib. The task has no internet egress, and only CloudFront plus WAF (#8) reaches it, so exposure is limited, but the findings are real. Fixing them means either a newer upstream 2.x tag or a derived image (`apk upgrade`), which turns "mirror" into "build". **Decision (Jason, 2026-12-07): keep the image as-is for now**; revisit before production or if a newer 2.x tag ships.

## Live check on AWS (2026-12-07, `make target-up MIN_TASKS=2`)
What the local spike couldn't cover, now checked on Fargate, the real RDS and the VPC endpoints:
- **`target-up`:** 15.5 minutes end to end (network 39 resources, data 10, compute 17; RDS takes most of it). The image pulled through the ECR endpoints, with no NAT.
- **db-bootstrap task:** `role_created: true`, `app_login_tls: true`, server 16.13. Certificate verification against the pinned `rds-ca-rsa2048-g1` us-west-2 root works with the real RDS chain and endpoint hostname. Offline mode was skipped as expected (empty DB).
- **Service:** 2 tasks running, one in each AZ (us-west-2a, us-west-2b), both healthy in the target group. Both logged `Database Connection Successful` and went into setup mode (empty DB, no traffic: only CloudFront can reach the ALB, and #8 adds it).
- **Task replacement:** after `ecs stop-task` on one task, ECS started a replacement in the same AZ, healthy 82 s later. The other task stayed healthy throughout.
- **Alarms:** all four OK.
- **`make down`:** compute 3m16s, data 1m58s, **network 2m12s** (was about 21 minutes with the Lambda's Hyperplane ENIs). Nothing left: no VPC, ENIs, RDS, snapshots, secrets, cluster, ALB, alarms, log groups or origin record. Terraform leaves task definitions INACTIVE, so `make down` now deletes them too.
