# wikijs-aws-migration — session lifecycle.
# Persistent: infra/bootstrap and infra/foundation (state in S3). `make down` never touches them.
# Per session: infra/legacy and infra/target/* (destroyed by `make down`).

SHELL  := /bin/bash
TF     ?= terraform
REGION ?= us-west-2
DOMAIN ?= chaujason.dev

BOOTSTRAP  := infra/bootstrap
FOUNDATION := infra/foundation
NETWORK    := infra/target/network
DATA       := infra/target/data
COMPUTE    := infra/target/compute
EDGE       := infra/target/edge
DMS_STACK  := infra/target/dms
LEGACY     := infra/legacy
BACKEND    := $(CURDIR)/backend.hcl
AWS        ?= aws

# Must match aws_s3_bucket.state in infra/bootstrap/main.tf.
STATE_BUCKET_PREFIX    := wikijs-aws-migration-tfstate-
LOCAL_BACKEND_OVERRIDE := $(BOOTSTRAP)/local_backend_override.tf

# `make down` order: target layers in reverse dependency order, then legacy.
DOWN_STACKS ?= infra/target/dms infra/target/edge infra/target/compute infra/target/data infra/target/network infra/legacy

# Pinned Wiki.js image (#7). The digest is the linux/arm64 image of the tag, the one
# scripts/wikijs-spike/run.sh tested. Change both together, and re-run the spike first.
WIKIJS_TAG      ?= 2.5.315
WIKIJS_DIGEST   ?= sha256:024eb003b62eb57001bac7d69abb3ee4ee2e7006141f620115a7a933c6acacca
WIKIJS_PLATFORM ?= linux/arm64
CRANE           ?= crane

# Every terraform/aws call made from here: the data layer needs the pin (even to destroy), and
# aws calls must not fall back to a laptop's default region.
export TF_VAR_wikijs_digest := $(WIKIJS_DIGEST)
export AWS_REGION           := $(REGION)

# The account-wide $50 alert lives outside Terraform (see README).
ACCOUNT_BUDGET ?= My Monthly Cost Budget

# Every directory holding a Terraform root, for validate/cost.
TF_STACKS = $(BOOTSTRAP) $(FOUNDATION) $(patsubst %/,%,$(sort $(dir $(wildcard infra/legacy/*.tf infra/target/*/*.tf))))

.PHONY: help bootstrap backend check-account-budget foundation-plan foundation-up down \
        db-bootstrap edge-check \
        fmt validate test cost legacy-up target-up seed seed-local-up seed-local-down mirror-image \
        migrate-start migrate-status migrate-stop verify-data cdc-lag \
        cutover rollback dns-weights probe probe-summary site-check loadtest edit-check \
        backup-now drill-canary restore-drill drill-verify

help:
	@echo "Persistent:  bootstrap foundation-plan foundation-up"
	@echo "Per session: legacy-up target-up edge-check down"
	@echo "Data:        seed seed-local-up seed-local-down mirror-image migrate-start migrate-status migrate-stop verify-data cdc-lag"
	@echo "Cutover:     probe loadtest cutover site-check edit-check probe-summary rollback dns-weights (docs/runbook/cutover.md)"
	@echo "Drill:       backup-now drill-canary restore-drill BACKUP_ARN=... drill-verify (docs/runbook/restore-drill.md)"
	@echo "Checks:      fmt validate test cost"

## --- Persistent stacks -------------------------------------------------------

# Creates the remote-state bucket once. Bootstrap's own state lives in that bucket
# (key bootstrap/terraform.tfstate), so on a fresh account it applies with a temporary
# local-backend override, then migrates the state into the bucket it just created.
# A non-empty local terraform.tfstate means an earlier run stopped before migrating: resume it.
bootstrap:
	@account=$$($(AWS) sts get-caller-identity --query Account --output text) || exit 1; \
	bucket=$(STATE_BUCKET_PREFIX)$$account; \
	if $(AWS) s3api head-bucket --bucket "$$bucket" >/dev/null 2>&1 && [ ! -s $(BOOTSTRAP)/terraform.tfstate ]; then \
	  echo "bootstrap: state bucket $$bucket already exists"; exit 0; \
	fi; \
	trap 'rm -f $(LOCAL_BACKEND_OVERRIDE)' EXIT; \
	printf 'terraform {\n  backend "local" {}\n}\n' > $(LOCAL_BACKEND_OVERRIDE); \
	$(TF) -chdir=$(BOOTSTRAP) init -input=false -reconfigure && $(TF) -chdir=$(BOOTSTRAP) apply || exit 1; \
	rm -f $(LOCAL_BACKEND_OVERRIDE); \
	printf 'bucket = "%s"\nregion = "%s"\n' "$$bucket" "$(REGION)" > $(BACKEND); \
	$(TF) -chdir=$(BOOTSTRAP) init -input=false -migrate-state -force-copy -backend-config=$(BACKEND) || exit 1; \
	echo "bootstrap: state migrated to s3://$$bucket/bootstrap/terraform.tfstate"

# Shared partial backend config (bucket + region); each stack sets its own key.
# The bucket name is fixed by infra/bootstrap/main.tf, so it comes from the account ID.
backend: bootstrap
	@account=$$($(AWS) sts get-caller-identity --query Account --output text) || exit 1; \
	printf 'bucket = "%s"\nregion = "%s"\n' "$(STATE_BUCKET_PREFIX)$$account" "$(REGION)" > $(BACKEND)
	@echo "wrote $(BACKEND)"

check-account-budget:
	@account=$$(aws sts get-caller-identity --query Account --output text) && \
	aws budgets describe-budget --account-id "$$account" --budget-name "$(ACCOUNT_BUDGET)" >/dev/null 2>&1 || \
	  { echo "ERROR: account budget '$(ACCOUNT_BUDGET)' not found. Recreate the \$$50 alert before deploying." >&2; exit 1; }
	@echo "account budget '$(ACCOUNT_BUDGET)' present"

foundation-plan: backend check-account-budget
	@zone=$$(aws route53 list-hosted-zones-by-name --dns-name "$(DOMAIN)" --max-items 1 \
	  --query "HostedZones[?Name=='$(DOMAIN).'].Id | [0]" --output text); \
	if [ -z "$$zone" ] || [ "$$zone" = "None" ]; then \
	  echo "ERROR: no hosted zone for $(DOMAIN); register the domain first." >&2; exit 1; \
	fi; \
	export TF_VAR_hosted_zone_id=$${zone#/hostedzone/}; \
	$(TF) -chdir=$(FOUNDATION) init -input=false -backend-config=$(BACKEND) && \
	$(TF) -chdir=$(FOUNDATION) plan -input=false -out=foundation.tfplan

foundation-up: foundation-plan
	@if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "Apply this foundation plan? [y/N] " ans; [ "$$ans" = "y" ] || { echo "aborted"; exit 1; }; \
	fi
	$(TF) -chdir=$(FOUNDATION) apply -input=false foundation.tfplan
	@rm -f $(FOUNDATION)/foundation.tfplan

## --- Per-session stacks ----------------------------------------------------

# Legacy "on-prem" host (#3). LETSENCRYPT=production for the rehearsal and video (ADR-001);
# staging otherwise, so rebuilds never touch production rate limits. Caddy's certificates
# persist in the foundation's caddy bucket. Waits for the site to answer over TLS, then seeds it
# (#4): that finishes the setup wizard right away, so the fresh site isn't left open to whoever
# reaches it first, and gives DMS (#9) content to migrate. SEED=0 skips the seed.
LETSENCRYPT ?= staging
SEED        ?= 1

legacy-up: backend check-account-budget
	@account=$$($(AWS) sts get-caller-identity --query Account --output text) || exit 1; \
	$(AWS) s3api head-bucket --bucket "wikijs-aws-migration-caddy-$$account" >/dev/null 2>&1 || \
	  { echo "ERROR: the caddy bucket is missing; run 'make foundation-up' first (#3 adds it)." >&2; exit 1; }
	$(TF) -chdir=$(LEGACY) init -input=false -backend-config=$(BACKEND)
	$(TF) -chdir=$(LEGACY) plan -input=false -out=legacy.tfplan -var "acme_ca=$(LETSENCRYPT)"
	@if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "Apply this legacy plan? [y/N] " ans; [ "$$ans" = "y" ] || { echo "aborted"; exit 1; }; \
	fi
	$(TF) -chdir=$(LEGACY) apply -input=false legacy.tfplan
	@rm -f $(LEGACY)/legacy.tfplan
	@SITE_HOST=wiki.$(DOMAIN) ACME_CA=$(LETSENCRYPT) \
	  PUBLIC_IP=$$($(TF) -chdir=$(LEGACY) output -raw public_ip) ./scripts/legacy-wait.sh
	@if [ "$(SEED)" = "1" ]; then $(MAKE) --no-print-directory seed WIKI_URL=; \
	else echo "legacy-up: SEED=0: the site is still in setup mode; run 'make seed' to finish it"; fi

# Synthetic seed content (#4): seed/pages and seed/assets, loaded through the Wiki.js API by
# seed/load.js, idempotently. Without WIKI_URL it seeds legacy (`make legacy-up` runs it). Local,
# no AWS: make seed-local-up; make seed WIKI_URL=http://localhost:3000; make seed-local-down.
seed:
	@TF="$(TF)" AWS="$(AWS)" LEGACY=$(LEGACY) WIKI_URL="$(WIKI_URL)" ./scripts/seed.sh

seed-local-up:
	@./seed/local.sh up

seed-local-down:
	@./seed/local.sh down

# Network (#5), data (#6), the db-bootstrap task, compute (#7), edge (#8: CloudFront, WAF,
# and the `aws` weighted record at weight 0), then dms (#9: replication instance, endpoints
# and a stopped task; `make migrate-start` runs it).
# Peers with the legacy VPC when the legacy stack is up (its `vpc_id` output, #3); without
# legacy there's nothing to migrate from, so dms is skipped too. DMS=0 skips it anyway.
# ENDPOINT_AZ_COUNT=2 for demo day; ECS_EXEC=1 adds the ssm endpoints and ECS Exec;
# MIN_TASKS=2 for the rehearsal and video (ADR-001).
ENDPOINT_AZ_COUNT ?= 1
ECS_EXEC          ?= 0
MIN_TASKS         ?= 1
DMS               ?= 1

target-up: backend check-account-budget
	@$(AWS) ecr describe-images --repository-name wikijs --image-ids imageDigest=$(WIKIJS_DIGEST) >/dev/null 2>&1 || \
	  { echo "ERROR: wikijs@$(WIKIJS_DIGEST) is not in ECR; run 'make mirror-image' first." >&2; exit 1; }
	@legacy_vpc=$$($(TF) -chdir=$(LEGACY) output -raw vpc_id 2>/dev/null || true); \
	case "$$legacy_vpc" in vpc-*) echo "target-up: peering with legacy $$legacy_vpc";; \
	  *) legacy_vpc=""; echo "target-up: legacy stack not up, skipping peering";; esac; \
	exec_flag=false; [ "$(ECS_EXEC)" = "1" ] && exec_flag=true; \
	$(TF) -chdir=$(NETWORK) init -input=false -backend-config=$(BACKEND) && \
	$(TF) -chdir=$(NETWORK) plan -input=false -out=network.tfplan \
	  -var "endpoint_az_count=$(ENDPOINT_AZ_COUNT)" -var "enable_ecs_exec=$$exec_flag" \
	  -var "legacy_vpc_id=$$legacy_vpc"
	@if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "Apply this network plan? [y/N] " ans; [ "$$ans" = "y" ] || { echo "aborted"; exit 1; }; \
	fi
	$(TF) -chdir=$(NETWORK) apply -input=false network.tfplan
	@rm -f $(NETWORK)/network.tfplan
	$(TF) -chdir=$(DATA) init -input=false -backend-config=$(BACKEND)
	$(TF) -chdir=$(DATA) plan -input=false -out=data.tfplan
	@if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "Apply this data plan? [y/N] " ans; [ "$$ans" = "y" ] || { echo "aborted"; exit 1; }; \
	fi
	$(TF) -chdir=$(DATA) apply -input=false data.tfplan
	@rm -f $(DATA)/data.tfplan
	@$(MAKE) --no-print-directory db-bootstrap
	@exec_flag=false; [ "$(ECS_EXEC)" = "1" ] && exec_flag=true; \
	$(TF) -chdir=$(COMPUTE) init -input=false -backend-config=$(BACKEND) && \
	$(TF) -chdir=$(COMPUTE) plan -input=false -out=compute.tfplan \
	  -var "min_tasks=$(MIN_TASKS)" -var "enable_ecs_exec=$$exec_flag"
	@if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "Apply this compute plan? [y/N] " ans; [ "$$ans" = "y" ] || { echo "aborted"; exit 1; }; \
	fi
	$(TF) -chdir=$(COMPUTE) apply -input=false compute.tfplan
	@rm -f $(COMPUTE)/compute.tfplan
	$(TF) -chdir=$(EDGE) init -input=false -backend-config=$(BACKEND)
	$(TF) -chdir=$(EDGE) plan -input=false -out=edge.tfplan
	@if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "Apply this edge plan? [y/N] " ans; [ "$$ans" = "y" ] || { echo "aborted"; exit 1; }; \
	fi
	$(TF) -chdir=$(EDGE) apply -input=false edge.tfplan
	@rm -f $(EDGE)/edge.tfplan
	@if [ "$(DMS)" != "1" ]; then echo "target-up: DMS=$(DMS), skipping the dms layer"; exit 0; fi; \
	case "$$($(TF) -chdir=$(LEGACY) output -raw vpc_id 2>/dev/null)" in vpc-*) ;; \
	  *) echo "target-up: legacy stack not up, skipping the dms layer"; exit 0;; esac; \
	$(TF) -chdir=$(DMS_STACK) init -input=false -backend-config=$(BACKEND) && \
	$(TF) -chdir=$(DMS_STACK) plan -input=false -out=dms.tfplan || exit 1; \
	if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "Apply this dms plan? [y/N] " ans; [ "$$ans" = "y" ] || { echo "aborted"; exit 1; }; \
	fi; \
	$(TF) -chdir=$(DMS_STACK) apply -input=false dms.tfplan && rm -f $(DMS_STACK)/dms.tfplan

# Issue #8 done-when against the live stacks: the target answers through CloudFront, WAF
# blocks a SQLi query string, and public DNS still resolves only to legacy (needs legacy up).
edge-check:
	@cf=$$($(TF) -chdir=$(EDGE) output -raw distribution_domain_name) || exit 1; \
	legacy_ip=$$($(TF) -chdir=$(LEGACY) output -raw public_ip) || \
	  { echo "ERROR: legacy is not up; the DNS check needs its public_ip (make legacy-up)." >&2; exit 1; }; \
	SITE_HOST=wiki.$(DOMAIN) DOMAIN=$(DOMAIN) CF_DOMAIN=$$cf LEGACY_IP=$$legacy_ip ./scripts/edge-check.sh

# One-off Fargate task (#7): creates/updates the Wiki.js DB role over verified TLS and proves
# the app SG path; sets offline mode once Wiki.js has created its schema. Safe to re-run.
db-bootstrap:
	@TF="$(TF)" AWS="$(AWS)" REGION=$(REGION) DATA=$(DATA) ./scripts/db-bootstrap.sh

# DMS migration (#9), in order: migrate-start (park Wiki.js, prepare RDS, full load, then CDC),
# verify-data (rows and checksums, legacy vs RDS), cdc-lag (edit a page on legacy, time it to
# RDS), migrate-status (any time), migrate-stop (stop CDC, finish RDS, start Wiki.js on it).
# See docs/notes/dms-migration.md.
MIGRATE_ENV = TF="$(TF)" AWS="$(AWS)" REGION=$(REGION) DMS_DIR=$(DMS_STACK) COMPUTE=$(COMPUTE) LEGACY=$(LEGACY)

migrate-start:  ; @$(MIGRATE_ENV) ./scripts/migrate-start.sh
migrate-status: ; @$(MIGRATE_ENV) ./scripts/migrate-status.sh
migrate-stop:   ; @$(MIGRATE_ENV) ./scripts/migrate-stop.sh
verify-data:    ; @$(MIGRATE_ENV) ./scripts/verify-data.sh
cdc-lag:        ; @$(MIGRATE_ENV) ./scripts/cdc-lag.sh

# Copies the pinned image into the foundation ECR repo (tasks have no NAT). Idempotent.
mirror-image:
	@WIKIJS_TAG=$(WIKIJS_TAG) WIKIJS_DIGEST=$(WIKIJS_DIGEST) WIKIJS_PLATFORM=$(WIKIJS_PLATFORM) \
	  REGION=$(REGION) AWS="$(AWS)" CRANE="$(CRANE)" ./scripts/mirror-image.sh

## --- Per-session teardown ----------------------------------------------------

# SNAPSHOT=1 keeps a final RDS snapshot (wikijs-final-<UTC timestamp>); default is none
# (ADR-001). Destroy reads skip_final_snapshot from state, so it is applied to the DB first.
SNAPSHOT ?= 0

# Terraform only deregisters ECS task definitions (they stay INACTIVE). After dms, compute or data
# is destroyed, their revisions are deleted too, so sessions leave nothing behind.
# (--family-prefix matches a family name exactly, so each family is listed.)
TASK_FAMILIES := wikijs wikijs-db-bootstrap wikijs-migrate

down:
	@for s in $(DOWN_STACKS); do \
	  case "$$s" in *foundation*|*bootstrap*) \
	    echo "ERROR: refusing to destroy persistent stack '$$s'" >&2; exit 1;; esac; \
	done
	@destroyed=0; purge_taskdefs=0; \
	for s in $(DOWN_STACKS); do \
	  ls "$$s"/*.tf >/dev/null 2>&1 || continue; \
	  $(TF) -chdir="$$s" init -input=false -backend-config=$(BACKEND) >/dev/null || exit 1; \
	  if [ -z "$$($(TF) -chdir="$$s" state list 2>/dev/null)" ]; then \
	    echo "down: $$s has no resources, skipping"; continue; \
	  fi; \
	  case "$$s" in */target/data) if [ "$(SNAPSHOT)" = "1" ]; then \
	    suffix=$$(date -u +%Y%m%d%H%M); \
	    echo "down: SNAPSHOT=1, final snapshot wikijs-final-$$suffix"; \
	    $(TF) -chdir="$$s" apply -input=false -auto-approve -target=aws_db_instance.main \
	      -var final_snapshot=true -var "snapshot_suffix=$$suffix" || exit 1; \
	  fi;; esac; \
	  echo "down: destroying $$s"; \
	  $(TF) -chdir="$$s" destroy -input=false -auto-approve || exit 1; \
	  destroyed=$$((destroyed + 1)); \
	  case "$$s" in */target/dms|*/target/compute|*/target/data) purge_taskdefs=1;; esac; \
	done; \
	if [ $$purge_taskdefs -eq 1 ]; then \
	  arns=""; \
	  for fam in $(TASK_FAMILIES); do \
	    arns="$$arns $$($(AWS) ecs list-task-definitions --status INACTIVE --family-prefix $$fam \
	      --query taskDefinitionArns --output text)" || exit 1; \
	  done; \
	  arns=$$(echo $$arns | tr ' ' '\n' | grep -v '^None$$' | tr '\n' ' '); \
	  if [ -n "$${arns// /}" ]; then \
	    echo "down: deleting $$(echo $$arns | wc -w | tr -d ' ') inactive wikijs task definition revision(s)"; \
	    printf '%s\n' $$arns | xargs -n 10 $(AWS) ecs delete-task-definitions --output text \
	      --query 'failures[]' --task-definitions >/dev/null || exit 1; \
	  fi; \
	fi; \
	if [ $$destroyed -eq 0 ]; then echo "down: nothing to destroy (foundation is persistent and untouched)"; \
	else echo "down: destroyed $$destroyed stack(s); foundation untouched"; fi

## --- Checks ------------------------------------------------------------------

fmt:
	$(TF) fmt -recursive -check infra

validate:
	@for s in $(TF_STACKS); do \
	  echo "validate: $$s"; \
	  $(TF) -chdir="$$s" init -input=false -backend=false >/dev/null && $(TF) -chdir="$$s" validate || exit 1; \
	done

# Offline terraform tests (mock providers) for every stack that has a tests/ dir.
TEST_STACKS = $(patsubst %/tests/,%,$(sort $(dir $(wildcard infra/*/tests/*.tftest.hcl infra/target/*/tests/*.tftest.hcl))))

test:
	@for s in $(TEST_STACKS); do \
	  echo "test: $$s"; \
	  $(TF) -chdir="$$s" init -input=false -backend=false >/dev/null && $(TF) -chdir="$$s" test || exit 1; \
	done
	./tests/make_down_test.sh
	./tests/ci_guards_test.sh
	./tests/bootstrap_test.sh
	node --test tests/*.test.js
	./tests/mirror_image_test.sh
	./tests/db_bootstrap_task_test.sh
	./tests/legacy_test.sh
	./tests/legacy_wait_test.sh
	./tests/edge_check_test.sh
	./tests/migrate_sql_test.sh
	./tests/migrate_scripts_test.sh
	./tests/cutover_scripts_test.sh
	./tests/restore_drill_test.sh
	./tests/seed_script_test.sh
	./tests/seed_local_test.sh

# Optional: needs infracost and INFRACOST_API_KEY.
cost:
	@if ! command -v infracost >/dev/null || [ -z "$$INFRACOST_API_KEY" ]; then \
	  echo "cost: skipped (install infracost and set INFRACOST_API_KEY)"; exit 0; \
	fi; \
	for s in $(TF_STACKS); do echo "== $$s"; infracost breakdown --path "$$s" || exit 1; done

## --- Cutover (#10, ADR-002 mode A) --------------------------------------------
# The order, gates and rollback are in docs/runbook/cutover.md. Each rehearsal's evidence goes
# to RESULTS (a directory per day): timeline.log (cutover and rollback steps), probe.log,
# k6-legacy.json and k6-target.json.
#   probe          one GET a second to https://wiki.<domain>, logging who answered; Ctrl-C ends it
#   loadtest       k6 (LABEL=legacy before the cutover, LABEL=target after; RATE, DURATION)
#   cutover        gates, write freeze, CDC drain, migrate-stop, target check, weight flip
#                  (FROM=<step> resumes: gates freeze drain finish check flip)
#   site-check     every seed page and asset answers 200 from EXPECT=cloudfront|caddy
#   edit-check     a scripted admin save (MODE=save) or a check that it's gone (MODE=absent),
#                  answered by EXPECT=cloudfront|caddy
#   probe-summary  read downtime, write window (< 300 s) and data-loss window from the logs
#   rollback       weights back to legacy, legacy unfrozen, data-loss window logged
#   dns-weights    the two records' current weights
RESULTS  ?= loadtest/results/$(shell date +%Y-%m-%d)
FROM     ?= gates
RATE     ?= 3
DURATION ?= 2m
CUTOVER_ENV = $(MIGRATE_ENV) EDGE=$(EDGE) RESULTS=$(RESULTS)

cutover:       ; @$(CUTOVER_ENV) FROM=$(FROM) ./scripts/cutover.sh
rollback:      ; @$(CUTOVER_ENV) ./scripts/rollback.sh
dns-weights:   ; @$(CUTOVER_ENV) ./scripts/dns-weights.sh show
probe:         ; @SITE_HOST=wiki.$(DOMAIN) ./scripts/probe.sh run $(RESULTS)/probe.log
probe-summary: ; @./scripts/probe.sh summary $(RESULTS)/probe.log $(RESULTS)/timeline.log
site-check:    ; @EXPECT=$(EXPECT) SITE_HOST=wiki.$(DOMAIN) ./scripts/site-check.sh
edit-check:    ; @MODE=$(MODE) EXPECT=$(EXPECT) RESULTS=$(RESULTS) SITE_HOST=wiki.$(DOMAIN) TF="$(TF)" AWS="$(AWS)" LEGACY=$(LEGACY) ./scripts/edit-check.sh
loadtest:      ; @LABEL=$(LABEL) RESULTS=$(RESULTS) SITE_HOST=wiki.$(DOMAIN) RATE=$(RATE) DURATION=$(DURATION) ./scripts/loadtest.sh

## --- Weekly restore drill (#22, ADR-001 Amendment 2) ------------------------------------------
# Steps, checks and cleanup: docs/runbook/restore-drill.md. Each step is stamped into DRILL_LOG
# (next to the day's cutover evidence); drill-verify writes the result to DRILL_JSON.
#   backup-now     on-demand AWS Backup job, target RDS -> foundation vault (deleted after 1 day);
#                  waits, prints the recovery point ARN and creation time. Needs DMS stopped
#   drill-canary   writes the page canary-after-backup on the target (the data the incident loses)
#   restore-drill  BACKUP_ARN=<recovery point ARN>: T0, Terraform replaces the DB from it
#                  (-var restore_snapshot_identifier), T1, forced ECS deployment, T2.
#                  Asks first; AUTO_APPROVE=1 doesn't
#   drill-verify   seed pages present and the canary absent, then writes DRILL_JSON
DRILL_LOG  ?= $(RESULTS)/restore-drill.log
DRILL_JSON ?= docs/results/restore-drill-$(shell date +%Y-%m-%d).json
DRILL_ENV   = TF="$(TF)" AWS="$(AWS)" REGION=$(REGION) FOUNDATION=$(FOUNDATION) DATA=$(DATA) \
              COMPUTE=$(COMPUTE) EDGE=$(EDGE) DMS_DIR=$(DMS_STACK) LEGACY=$(LEGACY) \
              SITE_HOST=wiki.$(DOMAIN) DRILL_LOG=$(DRILL_LOG)

backup-now:    ; @$(DRILL_ENV) ./scripts/backup-now.sh
drill-canary:  ; @$(DRILL_ENV) ./scripts/drill-wiki.sh canary
restore-drill: ; @$(DRILL_ENV) BACKUP_ARN="$(BACKUP_ARN)" AUTO_APPROVE=$(AUTO_APPROVE) ./scripts/restore-drill.sh
drill-verify:  ; @$(DRILL_ENV) DRILL_JSON=$(DRILL_JSON) ./scripts/drill-verify.sh
