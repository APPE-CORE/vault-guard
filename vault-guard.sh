#!/usr/bin/env bash
# vault-guard - encrypted, self-verifying server backups pushed to a private git repository.
#
#   snapshot (paths + hooks) -> tar -> zstd -> gpg AES256 -> verify (decrypt + list)
#   -> rotate (7 daily + 4 weekly) -> single-commit force-push to a private git remote
#
# Usage:
#   vault-guard.sh [--config FILE] [--dry-run] [--no-push]
#   vault-guard.sh [--config FILE] --verify ARCHIVE
#   vault-guard.sh [--config FILE] --restore ARCHIVE DEST_DIR
#
# Copyright (c) 2026 APPE-CORE - MIT License
set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------------------------------------------------------------- defaults ---
CONFIG="${VAULT_GUARD_CONFIG:-$SCRIPT_DIR/vault-guard.conf}"
MODE="backup"; DRY_RUN=0; NO_PUSH=0; ARCHIVE_ARG=""; DEST_ARG=""

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    -c|--config)  CONFIG="$2"; shift ;;
    -n|--dry-run) DRY_RUN=1 ;;
    --no-push)    NO_PUSH=1 ;;
    --verify)     MODE="verify"; ARCHIVE_ARG="${2:-}"; shift ;;
    --restore)    MODE="restore"; ARCHIVE_ARG="${2:-}"; DEST_ARG="${3:-}"; shift 2 ;;
    -V|--version) echo "vault-guard $VERSION"; exit 0 ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[ -f "$CONFIG" ] || { echo "config not found: $CONFIG (copy vault-guard.conf.example)" >&2; exit 2; }
# shellcheck source=/dev/null
. "$CONFIG"

# Values the config may set (with sane defaults)
NAME="${NAME:-$(hostname -s)}"
BACKUP_PATHS=("${BACKUP_PATHS[@]:-}")
EXCLUDES=("${EXCLUDES[@]:-}")
REQUIRED_ENTRIES=("${REQUIRED_ENTRIES[@]:-}")
HOOKS_DIR="${HOOKS_DIR:-$SCRIPT_DIR/hooks.d}"
STATE_DIR="${STATE_DIR:-$HOME/.local/state/vault-guard}"
REPO_DIR="${REPO_DIR:-$STATE_DIR/repo}"
KEY_FILE="${KEY_FILE:-$HOME/.config/vault-guard/secret}"
GIT_REMOTE="${GIT_REMOTE:-}"
GIT_BRANCH="${GIT_BRANCH:-main}"
GIT_SSH_KEY="${GIT_SSH_KEY:-}"
ZSTD_LEVEL="${ZSTD_LEVEL:-19}"
MAX_SIZE_MB="${MAX_SIZE_MB:-95}"            # GitHub rejects files > 100 MB
DAILY_KEEP="${DAILY_KEEP:-7}"
WEEKLY_KEEP="${WEEKLY_KEEP:-4}"
WEEKLY_DAY="${WEEKLY_DAY:-7}"               # ISO weekday (7 = Sunday)
NOTIFY_ENV="${NOTIFY_ENV:-$HOME/.config/vault-guard/notify.env}"
NOTIFY_WEEKLY_OK="${NOTIFY_WEEKLY_OK:-1}"
EXTRA_REPO_FILES=("${EXTRA_REPO_FILES[@]:-}")

mkdir -p "$STATE_DIR"
log()  { echo "$(date '+%F %T') $*"; }

# ------------------------------------------------------------ notifications ---
# Optional Telegram alerts. NOTIFY_ENV must define TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID.
notify() {
  [ "$DRY_RUN" = 1 ] && { log "(dry-run) notification skipped: $1"; return 0; }
  [ -f "$NOTIFY_ENV" ] || return 0
  # shellcheck source=/dev/null
  . "$NOTIFY_ENV"
  [ -n "${TELEGRAM_BOT_TOKEN:-}" ] && [ -n "${TELEGRAM_CHAT_ID:-}" ] || return 0
  curl -s -m 15 -o /dev/null "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" --data-urlencode "text=$1" || true
}

fail() {
  log "FAILED: $*"
  echo "$(date '+%F %T') $*" > "$STATE_DIR/LAST_FAILED"
  notify "⚠️ Backup '$NAME' failed ($(date '+%F %H:%M')): $*"
  exit 1
}

need() { command -v "$1" >/dev/null 2>&1 || fail "missing dependency: $1"; }
for b in tar zstd gpg git; do need "$b"; done

gpg_decrypt() { gpg --batch --quiet --pinentry-mode loopback --passphrase-file "$KEY_FILE" --decrypt "$1"; }

check_key() {
  [ -s "$KEY_FILE" ] || fail "encryption key file missing or empty: $KEY_FILE"
  local perm; perm=$(stat -c %a "$KEY_FILE")
  case "$perm" in 600|400) ;; *) log "warning: $KEY_FILE has mode $perm, 600 recommended" ;; esac
}

# --------------------------------------------------------- verify / restore ---
verify_archive() {
  local f="$1" list
  [ -f "$f" ] || fail "archive not found: $f"
  list=$(mktemp)
  gpg_decrypt "$f" | zstd -q -d | tar -tf - > "$list" || { rm -f "$list"; fail "archive unreadable: $f"; }
  local entry
  for entry in "${REQUIRED_ENTRIES[@]}"; do
    [ -z "$entry" ] && continue
    grep -q -- "$entry" "$list" || { rm -f "$list"; fail "archive incomplete, missing '$entry'"; }
  done
  log "verified $(basename "$f"): $(wc -l < "$list") entries"
  rm -f "$list"
}

if [ "$MODE" = "verify" ]; then
  check_key; verify_archive "$ARCHIVE_ARG"; exit 0
fi

if [ "$MODE" = "restore" ]; then
  check_key
  [ -n "$DEST_ARG" ] || { echo "usage: --restore ARCHIVE DEST_DIR" >&2; exit 2; }
  mkdir -p "$DEST_ARG"
  gpg_decrypt "$ARCHIVE_ARG" | zstd -q -d | tar -xf - -C "$DEST_ARG"
  log "restored into $DEST_ARG/snap"; exit 0
fi

# ------------------------------------------------------------------ backup ---
[ "$DRY_RUN" = 1 ] || check_key
[ "$NO_PUSH" = 1 ] || [ "$DRY_RUN" = 1 ] || [ -n "$GIT_REMOTE" ] || fail "GIT_REMOTE is not set (or use --no-push)"

exec 9>"$STATE_DIR/.lock"
flock -n 9 || { log "another run is in progress, exiting"; exit 0; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/vault-guard.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
SNAP="$WORK/snap"; mkdir -p "$SNAP"
STAMP=$(date +%Y-%m-%d_%H%M)
export SNAP STAMP NAME

# 1. Hooks: executable *.sh files in HOOKS_DIR write extra artefacts into $SNAP
#    (database dumps, application exports, ...). A failing hook fails the run.
if [ -d "$HOOKS_DIR" ]; then
  for hook in "$HOOKS_DIR"/*.sh; do
    [ -e "$hook" ] || continue
    [ -x "$hook" ] || { log "skip non-executable hook $(basename "$hook")"; continue; }
    if [ "$DRY_RUN" = 1 ]; then log "(dry-run) would run hook $(basename "$hook")"; continue; fi
    log "hook $(basename "$hook")"
    "$hook" || fail "hook $(basename "$hook")"
  done
fi

# 2. Selected paths
EXCL_ARGS=()
for e in "${EXCLUDES[@]}"; do [ -n "$e" ] && EXCL_ARGS+=("--exclude=$e"); done
EXISTING=()
for p in "${BACKUP_PATHS[@]}"; do
  [ -z "$p" ] && continue
  if [ -e "$p" ]; then EXISTING+=("$p"); else log "warning: path not found, skipped: $p"; fi
done

if [ "$DRY_RUN" = 1 ]; then
  log "(dry-run) paths: ${EXISTING[*]:-<none>}"
  [ ${#EXISTING[@]} -gt 0 ] && du -shc "${EXISTING[@]}" 2>/dev/null | sed 's/^/    /'
  log "(dry-run) excludes: ${EXCL_ARGS[*]:-<none>}"
  log "(dry-run) remote: ${GIT_REMOTE:-<none>} branch $GIT_BRANCH, rotation ${DAILY_KEEP}d + ${WEEKLY_KEEP}w"
  exit 0
fi

if [ ${#EXISTING[@]} -gt 0 ]; then
  tar -cf "$SNAP/files.tar" --ignore-failed-read "${EXCL_ARGS[@]}" -P "${EXISTING[@]}" 2>"$WORK/tar.err" \
    || { grep -v 'Removing leading' "$WORK/tar.err" >&2 || true; fail "tar of selected paths"; }
fi
crontab -l > "$SNAP/crontab.txt" 2>/dev/null || true
{ date; uname -a; df -h / 2>/dev/null; } > "$SNAP/system.txt"

# 3. Compress + encrypt
OUT="$WORK/$NAME-$STAMP.tar.zst.gpg"
tar -C "$WORK" -cf - snap | zstd -q -T0 "-$ZSTD_LEVEL" \
  | gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-file "$KEY_FILE" \
        --symmetric --cipher-algo AES256 -o "$OUT" || fail "compression/encryption"

# 4. Self-check: the archive must decrypt and list completely
verify_archive "$OUT"
SIZE=$(stat -c %s "$OUT")
if [ "$SIZE" -ge $((MAX_SIZE_MB * 1048576)) ]; then
  fail "archive too large ($((SIZE / 1048576)) MB > ${MAX_SIZE_MB} MB; biggest parts: $(cd "$SNAP" && du -sm -- * | sort -rn | head -3 | awk '{printf "%s %s MB, ", $2, $1}'))"
fi

if [ "$NO_PUSH" = 1 ]; then
  mkdir -p "$STATE_DIR/local"; cp "$OUT" "$STATE_DIR/local/"
  log "OK $STAMP ($SIZE bytes) kept locally in $STATE_DIR/local (--no-push)"; exit 0
fi

# 5. Rotation inside the git working copy
[ -n "$GIT_SSH_KEY" ] && export GIT_SSH_COMMAND="ssh -i $GIT_SSH_KEY -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
if [ ! -d "$REPO_DIR/.git" ]; then
  git clone -q "$GIT_REMOTE" "$REPO_DIR" 2>/dev/null || { mkdir -p "$REPO_DIR"; git -C "$REPO_DIR" init -q; git -C "$REPO_DIR" remote add origin "$GIT_REMOTE"; }
fi
cd "$REPO_DIR"
git config user.name "vault-guard"; git config user.email "vault-guard@localhost"
mkdir -p daily weekly

DOW=$(date +%u)
SLOT=$(( (10#$(date +%j) - 1) % DAILY_KEEP + 1 ))     # cycles 1..DAILY_KEEP
[ "$DAILY_KEEP" = 7 ] && SLOT=$DOW                      # 7 slots = weekday (1 = Monday)
rm -f "daily/$SLOT".*; cp "$OUT" "daily/$SLOT.$NAME-$STAMP.tar.zst.gpg"
if [ "$DOW" = "$WEEKLY_DAY" ] && [ "$WEEKLY_KEEP" -gt 0 ]; then
  W=$(( 10#$(date +%V) % WEEKLY_KEEP ))
  rm -f "weekly/w$W".*; cp "$OUT" "weekly/w$W.$NAME-$STAMP.tar.zst.gpg"
fi
for f in "${EXTRA_REPO_FILES[@]}"; do [ -n "$f" ] && [ -f "$f" ] && cp "$f" . ; done
{ echo "Last backup: $STAMP"; echo "Size: $SIZE bytes"; echo; ls -1 daily weekly; } > LATEST.txt

# One orphan commit, force-pushed: the remote only ever holds the current archives.
git checkout -q --orphan vault-guard-tmp
git add -A
git commit -q -m "backup $NAME $STAMP"
git branch -D "$GIT_BRANCH" >/dev/null 2>&1 || true
git branch -m "$GIT_BRANCH"
git push -q -f origin "$GIT_BRANCH" 2>&1 || fail "git push"
git reflog expire --expire=now --all 2>/dev/null || true
git gc -q --prune=now 2>/dev/null || true

rm -f "$STATE_DIR/LAST_FAILED"; date '+%F %T' > "$STATE_DIR/LAST_OK"
log "OK $STAMP ($SIZE bytes)"
if [ "$NOTIFY_WEEKLY_OK" = 1 ] && [ "$DOW" = "$WEEKLY_DAY" ]; then
  notify "✅ Backups '$NAME': week OK. Latest $STAMP, $((SIZE / 1048576)) MB, verified."
fi
exit 0
