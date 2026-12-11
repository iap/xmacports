#!/bin/bash
set -euo pipefail

DOTFILES_ROOT="${DOTFILES_ROOT:-$HOME/.dotfiles}"
TARGET="${1:-$HOME}"

_LOCK_DIR=""
if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -w "${XDG_RUNTIME_DIR:-}" ]; then
  _LOCK_DIR="${XDG_RUNTIME_DIR}/.dotfiles"
else
  _LOCK_DIR="/tmp"
fi
_LOCKFILE="${_LOCK_DIR}/.dotfiles-verify.lock"

mkdir -p "$_LOCK_DIR" 2> /dev/null || true

# Take the lock, or exit. The lock records the owner PID: a lock left behind by
# a killed run used to make every later run print a warning and exit 0 without
# checking anything, which reported success for a check that never ran. A lock
# whose owner is gone is reclaimed once; one with a live owner is a real
# concurrent run, and this one stands down.
_lock_acquire() {
  if (
    set -o noclobber
    : > "$_LOCKFILE"
  ) 2> /dev/null; then
    echo "$$" > "$_LOCKFILE"
    trap 'rm -f "$_LOCKFILE" 2>/dev/null || true' EXIT
    return 0
  fi
  local lock_pid
  lock_pid="$(cat "$_LOCKFILE" 2> /dev/null || true)"
  if [ -n "$lock_pid" ] && kill -0 "$lock_pid" 2> /dev/null; then
    echo "WARN: verify already running (pid $lock_pid)" >&2
    exit 0
  fi
  rm -f "$_LOCKFILE" 2> /dev/null || true
  if (
    set -o noclobber
    : > "$_LOCKFILE"
  ) 2> /dev/null; then
    echo "$$" > "$_LOCKFILE"
    trap 'rm -f "$_LOCKFILE" 2>/dev/null || true' EXIT
    return 0
  fi
  echo "WARN: verify already running ($_LOCKFILE exists)" >&2
  exit 0
}

_lock_acquire

exit_code=0

echo "[1/3] Checking DOTFILES_ROOT=$DOTFILES_ROOT"
if [ ! -d "$DOTFILES_ROOT" ]; then
  echo "MISSING: $DOTFILES_ROOT"
  exit 1
fi
if [ ! -r "$DOTFILES_ROOT/.bashrc" ] || [ ! -r "$DOTFILES_ROOT/.profile" ]; then
  echo "MISSING dotfiles config in $DOTFILES_ROOT"
  exit 1
fi

echo "[2/3] Checking symlink targets under $TARGET"
# No -L: with -L, find resolves each symlink and -type l matches only dangling
# ones, so a healthy link pointing at the WRONG file - the case this check
# exists to find - was classified as its target's type and skipped.
mismatches="$(find "$TARGET" -maxdepth 1 -type l 2> /dev/null | while IFS= read -r link; do
  target="$(readlink "$link" 2> /dev/null || true)"
  case "$target" in
    "$DOTFILES_ROOT"/*) ;;
    *) echo "MISMATCH: $link -> $target" ;;
  esac
done | sort -u)" || true
if [ -n "$mismatches" ]; then
  printf '%s\n' "$mismatches"
  exit_code=1
fi

echo "[3/3] Runtime path checks"
for path in "$HOME/.gnupg" "$HOME/.ssh" "$HOME/.config"; do
  if [ ! -d "$path" ]; then
    echo "MISSING dir: $path"
    exit_code=1
  fi
done

echo "Migration verification complete"
exit "$exit_code"
