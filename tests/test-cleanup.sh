#!/bin/bash
# Tests for scripts/cleanup.sh history pruning.
#
# The prunes rewrite history files in place, so each case runs the real script
# against a sandbox HOME and asserts exactly which lines survive: a leading
# untimestamped line must be kept (it used to be dropped), entries older than
# the cutoff must go, and newer ones must stay. cleanup.sh had no test at all.
set -u

DOTFILES_ROOT="${DOTFILES_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SCRIPT="$DOTFILES_ROOT/scripts/cleanup.sh"

pass=0
fail=0
ok() {
  pass=$((pass + 1))
  echo "  ok   $1"
}
no() {
  fail=$((fail + 1))
  echo "  FAIL $1"
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cleanup-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/home/.local/state/bash" "$TMP/home/.local/state/zsh" "$TMP/home/.cache"
export HOME="$TMP/home"
export XDG_STATE_HOME="$TMP/home/.local/state"
export XDG_CACHE_HOME="$TMP/home/.cache"
export HISTFILE="$XDG_STATE_HOME/bash/history"
ZSH_HISTORY="$XDG_STATE_HOME/zsh/history"

OLD=$(($(date +%s) - 8 * 86400))
NEW=$(($(date +%s) - 3600))

echo "cleanup.sh history pruning"
{
  printf 'leading untimestamped\n'
  printf '#%s\nold bash cmd\n' "$OLD"
  printf '#%s\nnew bash cmd\n' "$NEW"
} > "$HISTFILE"
{
  printf ': %s:0;old zsh cmd\n' "$OLD"
  printf ': %s:0;new zsh cmd\n' "$NEW"
} > "$ZSH_HISTORY"

# Closed stdin: the 7d path must not prompt, and read must not abort it.
bash "$SCRIPT" 7d > "$TMP/out" 2>&1 < /dev/null
rc=$?
if [ "$rc" -eq 0 ]; then ok "exits 0 without a TTY"; else no "exited $rc without a TTY: $(tail -2 "$TMP/out")"; fi

grep -q 'new bash cmd' "$HISTFILE" && ok "keeps a recent bash entry" || no "dropped a recent bash entry"
grep -q 'old bash cmd' "$HISTFILE" && no "kept an expired bash entry" || ok "drops an expired bash entry"
if grep -q 'leading untimestamped' "$HISTFILE"; then
  ok "keeps a line before the first timestamp"
else
  no "dropped a line before the first timestamp"
fi

grep -q 'new zsh cmd' "$ZSH_HISTORY" && ok "keeps a recent zsh entry" || no "dropped a recent zsh entry"
grep -q 'old zsh cmd' "$ZSH_HISTORY" && no "kept an expired zsh entry" || ok "drops an expired zsh entry"

echo "  ---"
echo "  Total: $((pass + fail))  Passed: $pass  Failed: $fail"
[ "$fail" -eq 0 ]
