#!/usr/bin/env bash
# Test the PostgreSQL rollback on a lab that was just upgraded from 17.
# DESTRUCTIVE: for CI or throwaway labs only.
#
#   test-rollback.sh refuse     bad backups are refused, database untouched
#   test-rollback.sh rollback   roll back to 17 with the pre-upgrade backup
set -euo pipefail
source "$(dirname "$0")/lib.sh"

[[ "${CI:-}" == true || "${FORCE:-0}" == 1 ]] || die "Destructive test. Re-run with FORCE=1."
require_env
export POSTGRES_VERSION=17-alpine FORCE=1
DB="$(db_ctr)"
BACKUP_DIR="${BACKUP_DIR:-backups}"
BAD="$BACKUP_DIR/test-bad"
trap 'rm -rf "$BAD"' EXIT

backups()  { find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name '2*-*' | sort; }
major()    { docker exec "$DB" sh -c 'echo "$PG_MAJOR"'; }
repos()    { docker exec "$DB" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc 'select count(*) from repository'; }
good="$(backups | head -n1)"               # taken by the upgrade, on 17
[[ -n "$good" ]] || die "No backup from the upgrade found"

refuse() {  # description
  local id before; id="$(docker inspect -f '{{.Id}}' "$DB")"; before="$(repos)"
  if BACKUP="$BAD" ./scripts/upgrade-postgres.sh; then die "$1: should have been refused"; fi
  [[ "$(docker inspect -f '{{.Id}}' "$DB")" == "$id" && "$(repos)" == "$before" ]] || die "$1: database was touched"
  pass "$1 refused, database untouched"
}

case "${1:-}" in
  refuse)
    rm -rf "$BAD"; cp -r "$good" "$BAD"
    echo corrupt >> "$BAD/db.dump"
    refuse "corrupt backup"

    # A dump written by the newer server, with valid checksums.
    docker exec "$DB" pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc > "$BAD/db.dump"
    (cd "$BAD" && sha256sum db.dump gitea-data.tar.gz > SHA256SUMS)
    refuse "dump from a newer PostgreSQL"
    ;;
  rollback)
    count="$(backups | wc -l)"
    # BACKUP_KEEP=1 would prune the backup being restored if it were honoured.
    BACKUP_KEEP=1 BACKUP="$good" ./scripts/upgrade-postgres.sh
    [[ "$(major)" == 17 ]] || die "expected PostgreSQL 17, got $(major)"
    [[ "$(repos)" -ge 1 ]] || die "repositories missing after the rollback"
    [[ -d "$good" ]] || die "the restored backup was pruned"
    [[ "$(backups | wc -l)" -eq $((count + 1)) ]] || die "no safety backup of the state before the rollback"
    pass "rolled back to PostgreSQL 17 with a safety backup"
    ;;
  *) die "Usage: $0 refuse | rollback" ;;
esac
