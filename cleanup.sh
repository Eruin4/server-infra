#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
exec 3>&1 4>&2

RECORDINGS_DIR="${RECORDINGS_DIR-/srv/storage/home_voice_recordings}"
WAV_RETENTION_DAYS="${WAV_RETENTION_DAYS-7}"
LOG_FILE="${LOG_FILE-/home/eruin/project/infra/cleanup.log}"

die() { echo "cleanup: $*" >&4; exit 1; }
mode=
recordings_only=false
if [[ $# == 1 && $1 == --help ]]; then
  echo "Usage: $0 [--dry-run|--apply] [--recordings-only] (default: --dry-run)"
  exit 0
fi
for option in "$@"; do
  case "$option" in
    --dry-run|--apply)
      [[ -z "$mode" ]] || die "choose one of --dry-run or --apply"
      mode=${option#--}
      ;;
    --recordings-only)
      ! "$recordings_only" || die "--recordings-only was specified twice"
      recordings_only=true
      ;;
    *) die "unknown option: $option" ;;
  esac
done
mode=${mode:-dry-run}

[[ -n "$LOG_FILE" ]] || die "LOG_FILE must not be empty"
[[ "$WAV_RETENTION_DAYS" =~ ^[0-9]+$ ]] || die "WAV_RETENTION_DAYS must be a nonnegative integer"
[[ "$RECORDINGS_DIR" = /* && -d "$RECORDINGS_DIR" ]] || die "RECORDINGS_DIR must be an existing absolute directory"
RECORDINGS_DIR=$(realpath -e -- "$RECORDINGS_DIR")
# Refuse filesystem roots, top-level directories and ancestors of our own
# working/home directories or the default recordings directory.
[[ "$RECORDINGS_DIR" != / && "${RECORDINGS_DIR#/}" = */* ]] || die "unsafe RECORDINGS_DIR"
for protected in "${HOME:?}" "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"; do
  [[ "$protected" != "$RECORDINGS_DIR" && "$protected" != "$RECORDINGS_DIR/"* ]] || die "RECORDINGS_DIR contains a protected directory"
done
[[ /srv/storage/home_voice_recordings != "$RECORDINGS_DIR/"* ]] || die "RECORDINGS_DIR contains the default recordings directory"
if [[ "$mode" = apply ]] && ! "$recordings_only"; then
  command -v docker >/dev/null || die "docker is required for --apply"
fi

# Keep stderr visible to cron even though command output is logged.
on_error() {
  local status=$?
  echo "cleanup failed (exit $status); see $LOG_FILE" >&4
  exit "$status"
}
trap on_error ERR
mkdir -p -- "$(dirname -- "$LOG_FILE")"
exec 9>"$LOG_FILE.lock"
flock -n 9 || die "another run holds $LOG_FILE.lock"
manifest=$(mktemp)
trap 'rm -f -- "$manifest"' EXIT
log() { printf '%s\n' "$*"; printf '%s\n' "$*" >&3; }

{
  log "[$(date --iso-8601=seconds)] cleanup $mode: $RECORDINGS_DIR"
  find_status=0
  if [[ "$mode" = apply ]]; then
    find "$RECORDINGS_DIR" -xdev -type f -name '*.wav' -mtime +"$WAV_RETENTION_DAYS" -delete -print0 >"$manifest" || find_status=$?
  else
    find "$RECORDINGS_DIR" -xdev -type f -name '*.wav' -mtime +"$WAV_RETENTION_DAYS" -print0 >"$manifest" || find_status=$?
  fi
  count=0
  while IFS= read -r -d '' path; do
    printf '%s: %q\n' "$mode" "$path"
    printf '%s: %q\n' "$mode" "$path" >&3
    count=$((count + 1))
  done <"$manifest"
  if [[ "$mode" = apply ]]; then
    log "Removed $count WAV file(s) (find exit $find_status)."
  else
    log "Would remove $count WAV file(s) (find exit $find_status)."
  fi
  (( find_status == 0 )) || die "recording cleanup incomplete; Docker pruning skipped (see $LOG_FILE)"
  if "$recordings_only"; then
    log "Docker pruning excluded."
  elif [[ "$mode" = apply ]]; then
    log "Pruning dangling Docker images (all ages) and unused build cache older than 168h."
    docker image prune -f
    docker builder prune -f --filter until=168h
  else
    log "Would run: docker image prune -f"
    log "Would run: docker builder prune -f --filter until=168h"
    log "Docker candidate counts/bytes are unavailable without pruning."
  fi
  log "[$(date --iso-8601=seconds)] cleanup complete ($mode)"
} >>"$LOG_FILE" 2>&1
