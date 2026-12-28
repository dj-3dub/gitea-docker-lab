#!/usr/bin/env bash
# Test scripts/offsite.sh against a temporary local restic repository.
# Needs .env and secrets/ (make bootstrap), but not a running lab.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

require_env
WORK="$(mktemp -d)"
export BACKUP_DIR="tmp/test-offsite-$$"     # relative to the repo, like the real one
trap 'rm -rf "$WORK" "$BACKUP_DIR"' EXIT
export RESTIC_REPOSITORY="$WORK/repo" OFFSITE_KEEP="--keep-last 2"
export XDG_CACHE_HOME="$WORK/cache"

for n in 1 2 3 4; do
  mkdir -p "$BACKUP_DIR/2026010${n}-033000"
  echo "$n" > "$BACKUP_DIR/2026010${n}-033000/file"
done

banner "Off-site Test"

if ./scripts/offsite.sh push >/dev/null 2>&1; then die "push worked without a repository directory"; fi
[[ ! -e "$RESTIC_REPOSITORY" ]] || die "push created $RESTIC_REPOSITORY"
pass "missing directory (unmounted share) is refused"

mkdir "$RESTIC_REPOSITORY"
if ./scripts/offsite.sh push >/dev/null 2>&1; then die "push worked without a repository"; fi
[[ -z "$(ls -A "$RESTIC_REPOSITORY")" ]] || die "push initialised a repository"
[[ ! -e "$BACKUP_DIR/.offsite-last" ]] || die "failed push was recorded as a success"
pass "empty directory (empty mount point) is refused"

./scripts/offsite.sh init >/dev/null
./scripts/offsite.sh init >/dev/null
pass "init creates the repository and can be repeated"

for dir in "$BACKUP_DIR"/2026*; do ./scripts/offsite.sh push "$dir" >/dev/null; done
count="$(find "$RESTIC_REPOSITORY/snapshots" -type f | wc -l)"
[[ "$count" -eq 2 ]] || die "expected 2 snapshots after retention, found $count"
pass "retention kept 2 of 4 snapshots"

summary
