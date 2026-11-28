#!/usr/bin/env bash
# Sync a secondary (local) checkout with the trading server's /opt/trade.
#
# The PRIMARY working copy is the git checkout at /opt/trade on the server:
# code changes are made there and travel via git (commit/push on the server,
# `git pull` locally). This script exists for the server-generated data.
#
#   pull  (default, server → local): copy ONLY trading-data/ and reports/ back
#                            down (additive — never deletes local files).
#   push  (local → server):  mirror the repo into /opt/trade with --delete,
#                            skipping caches/venv/logs AND the server-owned
#                            data dirs. REFUSED when the remote dir is a git
#                            checkout (it would desync its .git from the
#                            working tree); override with --force-push.
#   both:                    push then pull (same --force-push rule).
#
# Usage:
#   scripts/sync-trade.sh [pull|push|both] [-n|--dry-run] [--force-push]
#
#   scripts/sync-trade.sh -n            # preview the pull
#   scripts/sync-trade.sh               # fetch trading-data + reports
#
# Server + paths come from env (or the repo's .envrc, sourced if present):
# TRADE_HOST (required), TRADE_USER, TRADE_SSH_KEY, TRADE_REMOTE_DIR,
# TRADE_LOCAL_DIR.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_DIR="${TRADE_LOCAL_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"

# direnv is optional: load the gitignored .envrc ourselves so TRADE_* is set.
# shellcheck disable=SC1091
[ -f "$LOCAL_DIR/.envrc" ] && . "$LOCAL_DIR/.envrc"

# --- Config (env-overridable) ------------------------------------------------
REMOTE_HOST="${TRADE_HOST:-}"
REMOTE_USER="${TRADE_USER:-ubuntu}"
SSH_KEY="${TRADE_SSH_KEY:-$HOME/Etc/ingomaniak_ssh.key}"
REMOTE_DIR="${TRADE_REMOTE_DIR:-/opt/trade}"

# Never pushed (secrets, caches, virtualenvs, logs, VCS). Unanchored → matched
# at any depth (e.g. node_modules under ui/, any nested __pycache__-style cruft).
EXCLUDES=(
  ".env"          # secrets — keep local, never ship to the server
  ".git/"
  "tmp/"
  "logs/"
  "venv/"
  ".venv/"
  "node_modules/"
  # Runtime state generated ON the server — a --delete push must not wipe it:
  ".vertx/"                              # IB Gateway TLS keystore / file cache
  "/vendor/tradingview-mcp/screenshots/" # chart captures from server-side analyses
)

# Server-authoritative: generated ON the box and pulled back to local. Excluded
# from push (so a --delete push can't touch them) and are the ONLY things pull
# fetches. Anchored with a leading slash → only the repo-root dirs, not any
# same-named subdir. Keep this the single source of truth for both directions.
PULL_DIRS=(trading-data reports)

# --- Args --------------------------------------------------------------------
MODE=pull
DRYRUN=""
FORCE_PUSH=""
while [ $# -gt 0 ]; do
  case "$1" in
    push|pull|both) MODE="$1" ;;
    -n|--dry-run)   DRYRUN="--dry-run" ;;
    --force-push)   FORCE_PUSH=1 ;;
    -h|--help)      awk 'NR==1{next} /^#/{sub(/^# ?/,"");print;next} {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "sync-trade: unknown argument '$1'" >&2; exit 2 ;;
  esac
  shift
done

if [ -z "$REMOTE_HOST" ]; then
  echo "sync-trade: set TRADE_HOST (env or $LOCAL_DIR/.envrc)" >&2
  exit 2
fi

log() { printf '\n\033[1;36m[sync-trade] %s\033[0m\n' "$*"; }

# One multiplexed connection for every ssh/rsync call: the server rate-limits
# new SSH connections (a pull alone would otherwise open four).
CM_OPTS="-o ControlMaster=auto -o ControlPath=/tmp/sync-trade-%C -o ControlPersist=60"
SSH_OPTS=(-o ConnectTimeout=20 -o StrictHostKeyChecking=accept-new $CM_OPTS -i "$SSH_KEY")
RSH="ssh -o ConnectTimeout=20 -o StrictHostKeyChecking=accept-new $CM_OPTS -i $SSH_KEY"
REMOTE="$REMOTE_USER@$REMOTE_HOST"

remote_ssh() { ssh "${SSH_OPTS[@]}" "$REMOTE" "$@"; }

# --- Ensure the remote dir exists and is writable by us ----------------------
# /opt is root-owned; create /opt/trade once and hand it to $REMOTE_USER so all
# rsync (both directions) runs without sudo. No-op once it's already writable.
ensure_remote_dir() {
  if [ -n "$DRYRUN" ]; then
    remote_ssh "[ -w '$REMOTE_DIR' ] && echo '[dry-run] $REMOTE_DIR already writable' || echo '[dry-run] would create $REMOTE_DIR (sudo mkdir + chown $REMOTE_USER)'"
    return 0
  fi
  remote_ssh "[ -w '$REMOTE_DIR' ] || { sudo mkdir -p '$REMOTE_DIR' && sudo chown '$REMOTE_USER':'$REMOTE_USER' '$REMOTE_DIR'; }"
}

do_push() {
  if [ -z "$FORCE_PUSH" ] && remote_ssh "test -d '$REMOTE_DIR/.git'"; then
    echo "sync-trade: $REMOTE_DIR on $REMOTE_HOST is the primary git checkout —" \
      "change code there and move it with git. Refusing to rsync over it" \
      "(pass --force-push to override)." >&2
    exit 1
  fi
  ensure_remote_dir
  local args=(-az --delete --human-readable --info=progress2 --partial)
  [ -n "$DRYRUN" ] && args+=("$DRYRUN")
  local e
  for e in "${EXCLUDES[@]}"; do args+=(--exclude "$e"); done
  for e in "${PULL_DIRS[@]}"; do args+=(--exclude "/$e/"); done
  log "PUSH${DRYRUN:+ (dry-run)}  $LOCAL_DIR/  →  $REMOTE:$REMOTE_DIR/"
  rsync "${args[@]}" -e "$RSH" "$LOCAL_DIR/" "$REMOTE:$REMOTE_DIR/"
}

do_pull() {
  local d
  for d in "${PULL_DIRS[@]}"; do
    if ! remote_ssh "test -d '$REMOTE_DIR/$d'"; then
      log "PULL${DRYRUN:+ (dry-run)}  skip: $REMOTE_DIR/$d not on server yet"
      continue
    fi
    local args=(-az --human-readable --info=progress2 --partial --mkpath)
    [ -n "$DRYRUN" ] && args+=("$DRYRUN")
    log "PULL${DRYRUN:+ (dry-run)}  $REMOTE:$REMOTE_DIR/$d/  →  $LOCAL_DIR/$d/"
    rsync "${args[@]}" -e "$RSH" "$REMOTE:$REMOTE_DIR/$d/" "$LOCAL_DIR/$d/"
  done
}

case "$MODE" in
  push) do_push ;;
  pull) do_pull ;;
  both) do_push; do_pull ;;
esac

log "done (${MODE}${DRYRUN:+, dry-run})"
