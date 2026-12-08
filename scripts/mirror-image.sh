#!/usr/bin/env bash
# Mirror the pinned Wiki.js image into the foundation ECR repo (Issue #7). Fargate tasks have
# no NAT, so they can't pull from Docker Hub. Called by `make mirror-image`, which sets:
#   WIKIJS_TAG       upstream tag, also the ECR tag (the repo's tags are immutable)
#   WIKIJS_DIGEST    digest of that tag's image for WIKIJS_PLATFORM (the one the spike tested)
#   WIKIJS_PLATFORM  e.g. linux/arm64; one platform only, so ECR holds a plain image and the
#                    "keep last 5" lifecycle rule has no untagged index children to expire
# Optional: REGION (us-west-2), REPO (wikijs), AWS and CRANE (binaries, for tests).
# Idempotent: exits 0 without copying when ECR already holds the pinned digest.
set -euo pipefail

: "${WIKIJS_TAG:?}" "${WIKIJS_DIGEST:?}" "${WIKIJS_PLATFORM:?}"
REGION=${REGION:-us-west-2}
REPO=${REPO:-wikijs}
AWS=${AWS:-aws}
CRANE=${CRANE:-crane}
UPSTREAM=docker.io/requarks/wiki

command -v "$CRANE" >/dev/null || { echo "mirror-image: needs crane (brew install crane)" >&2; exit 1; }

# The pin must still be what the tag serves upstream: a mismatch means the tag was re-pushed
# (or the pin has a typo). Re-run the spike before changing WIKIJS_DIGEST.
upstream=$("$CRANE" digest --platform "$WIKIJS_PLATFORM" "$UPSTREAM:$WIKIJS_TAG")
if [ "$upstream" != "$WIKIJS_DIGEST" ]; then
  echo "mirror-image: $UPSTREAM:$WIKIJS_TAG ($WIKIJS_PLATFORM) is $upstream, pinned $WIKIJS_DIGEST" >&2
  exit 1
fi

account=$("$AWS" sts get-caller-identity --query Account --output text)
registry="$account.dkr.ecr.$REGION.amazonaws.com"
dst="$registry/$REPO:$WIKIJS_TAG"
"$AWS" ecr get-login-password --region "$REGION" | "$CRANE" auth login "$registry" -u AWS --password-stdin >/dev/null

existing=$("$CRANE" digest "$dst" 2>/dev/null || true)
if [ "$existing" = "$WIKIJS_DIGEST" ]; then
  echo "mirror-image: $dst already holds $WIKIJS_DIGEST"
elif [ -n "$existing" ]; then
  echo "mirror-image: $dst holds $existing, not $WIKIJS_DIGEST (tags are immutable; use a new tag)" >&2
  exit 1
else
  # By digest: copies exactly the pinned single-platform image, whatever the tag points at now.
  "$CRANE" copy "$UPSTREAM@$WIKIJS_DIGEST" "$dst"
  copied=$("$CRANE" digest "$dst")
  [ "$copied" = "$WIKIJS_DIGEST" ] || { echo "mirror-image: $dst is $copied after copy" >&2; exit 1; }
  echo "mirror-image: copied $UPSTREAM:$WIKIJS_TAG ($WIKIJS_PLATFORM) to $dst"
fi
echo "$registry/$REPO@$WIKIJS_DIGEST"
