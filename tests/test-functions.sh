#!/bin/bash
# Function tests for dotfiles
# shellcheck disable=SC2016
# shellcheck disable=SC2015
# shellcheck disable=SC2086

set -u

DOTFILES="${DOTFILES_ROOT:-$HOME/.dotfiles}"
PASSED=0
FAILED=0

pass() {
  echo "PASS: $1"
  PASSED=$((PASSED + 1))
}

fail() {
  echo "FAIL: $1"
  FAILED=$((FAILED + 1))
}

check() {
  local desc="$1"
  shift
  if "$@"; then
    pass "$desc"
  else
    fail "$desc"
  fi
}

echo "Dotfiles Function Tests"
date '+%Y-%m-%d %H:%M:%S'
echo

echo "1. File structure"
for f in \
  "$DOTFILES/.zshrc" \
  "$DOTFILES/.zprofile" \
  "$DOTFILES/.bashrc" \
  "$DOTFILES/.profile" \
  "$DOTFILES/shared/platform.sh" \
  "$DOTFILES/shared/prompt.sh" \
  "$DOTFILES/shared/functions.sh" \
  "$DOTFILES/shared/aliases.sh"; do
  check "exists: $(basename $f)" test -f "$f"
done
echo

echo "2. Syntax"
for f in \
  "$DOTFILES/.zshrc" \
  "$DOTFILES/.zprofile" \
  "$DOTFILES/shared/prompt.sh"; do
  check "zsh syntax: $(basename $f)" zsh -n "$f"
done
for f in \
  "$DOTFILES/.bashrc" \
  "$DOTFILES/.profile" \
  "$DOTFILES/shared/platform.sh" \
  "$DOTFILES/shared/functions.sh" \
  "$DOTFILES/shared/aliases.sh"; do
  check "bash syntax: $(basename $f)" bash -n "$f"
done
echo

echo "3. Environment loader"
check "platform loader survives set -u" bash --noprofile --norc -c '
  set -u
  source "'"$DOTFILES"'/shared/platform.sh"
'
check "zsh env loader survives set -u" zsh -c '
  set -u
  source "'"$DOTFILES"'/shared/platform.sh"
'
check "platform loader dedupes PATH" /bin/bash --noprofile --norc -c '
  set -u
  unset DOTFILES_ENV_LOADED DOTFILES_PLATFORM_LOADED
  PATH="/tmp/path-a:/tmp/path-b:/tmp/path-a"
  export PATH
  source "'"$DOTFILES"'/shared/platform.sh"
  local_count=0
  local_seen=""
  IFS=":"
  for segment in $PATH; do
    [ -z "$segment" ] && continue
    case ":${local_seen}:" in
      *":${segment}:"*) local_count=$((local_count + 1)) ;;
      *) local_seen="${local_seen:+${local_seen}:}${segment}" ;;
    esac
  done
  [ "$local_count" -eq 0 ]
'
# Regression: zsh does NOT word-split unquoted parameters, so a
# `for seg in $PATH` dedupe silently no-ops there while passing under bash.
# path_dedupe must be POSIX parameter-expansion based. Test in zsh explicitly.
check "platform loader dedupes PATH under zsh" zsh -c '
  unset DOTFILES_ENV_LOADED DOTFILES_PLATFORM_LOADED
  PATH="/tmp/path-a:/tmp/path-b:/tmp/path-a"
  export PATH
  source "'"$DOTFILES"'/shared/platform.sh"
  dupes=$(printf "%s" "$PATH" | tr ":" "\n" | sort | uniq -d | wc -l | tr -d " ")
  [ "$dupes" -eq 0 ]
'
# Regression: path_prepend_if_present used to return early when a dir was ALREADY in
# PATH, so any dir inherited from /etc/paths or the parent environment kept its
# original position. ~/.local/bin therefore stayed behind /usr/local/bin and /usr/bin
# on macOS, and a git installed there was never the one `git` resolved to. An
# already-present dir must still be MOVED to the front.
#
# PATH must be read through a subshell (command substitution), not as a variable:
# these blocks run under `bash -c`, which is itself a child, so a PATH assignment made
# by the function can never be seen by a direct [ "$PATH" = ... ] test here. That
# would assert nothing and pass for the wrong reason.
D="$DOTFILES"
export D
check "an already-present PATH dir is moved to the front" bash -c '
  unset DOTFILES_PLATFORM_LOADED
  source "$D/shared/platform.sh"
  A="$(mktemp -d)"; B="$(mktemp -d)"; C="$(mktemp -d)"
  result="$(PATH="$A:$B:$C"
    path_prepend_if_present "$C"
    path_prepend_if_present "$C"   # idempotent
    printf "%s" "$PATH")"
  rm -rf "$A" "$B" "$C"
  [ "$result" = "$C:$A:$B" ]
'
check "the local bin dir outranks the system dirs on a macOS-style PATH" bash -c '
  unset DOTFILES_PLATFORM_LOADED
  source "$D/shared/platform.sh"
  # Use a throwaway HOME rather than the operator'"'"'s. This block creates the
  # local bin dir to give the prepend something real to move, and pointing that at
  # $HOME would litter the operator'"'"'s account with ~/.local/bin (and fail outright
  # on a read-only home).
  fake_home="$(mktemp -d)"
  local_bin="$fake_home/.local/bin"
  mkdir -p "$local_bin"
  # The real shape on this host: EVERY dir the platform loop lists is already in
  # the inherited PATH, and the local bin dir sits behind the system dirs. Under the
  # old early-return each entry was therefore a no-op and none were reordered.
  result="$(PATH="/usr/local/bin:/usr/bin:/bin:$local_bin"
    export PATH
    for dir in /usr/local/bin /usr/bin /bin "$local_bin"; do
      path_prepend_if_present "$dir"
    done
    printf "%s" "$PATH")"
  rm -rf "$fake_home"
  local_pos=$(printf "%s" "$result" | tr ":" "\n" | grep -n -x "$local_bin" | cut -d: -f1)
  usr_pos=$(printf "%s" "$result" | tr ":" "\n" | grep -n -x "/usr/bin" | cut -d: -f1)
  [ -n "$local_pos" ] && [ -n "$usr_pos" ] && [ "$local_pos" -lt "$usr_pos" ]
'
# Regression: the same fix must hold under zsh, where unquoted parameter expansion
# does not word-split.
check "PATH prepend reorders an existing dir under zsh" zsh -c '
  unset DOTFILES_PLATFORM_LOADED
  source "$D/shared/platform.sh"
  A="$(mktemp -d)"; B="$(mktemp -d)"; C="$(mktemp -d)"
  result="$(PATH="$A:$B:$C"
    path_prepend_if_present "$C"
    printf "%s" "$PATH")"
  rm -rf "$A" "$B" "$C"
  [ "$result" = "$C:$A:$B" ]
'
# Regression: sourced modules must NOT leak shell options into the caller.
# A top-level `set -u` in a sourced file turns on nounset for the user's
# interactive shell, which breaks Apple /etc/zshrc and any unset-var read.
check "sourced modules do not leak nounset (bash)" bash --noprofile --norc -c '
  source "'"$DOTFILES"'/shared/platform.sh"
  source "'"$DOTFILES"'/shared/functions.sh"
  source "'"$DOTFILES"'/shared/aliases.sh"
  case "$-" in *u*) exit 1 ;; esac
  exit 0
'
check "sourced modules do not leak nounset (zsh)" zsh -c '
  source "'"$DOTFILES"'/shared/platform.sh"
  source "'"$DOTFILES"'/shared/functions.sh"
  source "'"$DOTFILES"'/shared/prompt.sh"
  [[ -o nounset ]] && exit 1
  exit 0
'
check "platform loader discovers /opt/local/bin gpg when present" /bin/bash --noprofile --norc -c '
  set -u
  PATH="/usr/bin:/bin"
  export PATH
  source "'"$DOTFILES"'/shared/platform.sh"
  if [ -x /opt/local/bin/gpg ]; then
    /opt/local/bin/gpg --version > /dev/null 2>&1
  else
    true
  fi
'
echo

echo "4. Symlinks (requires make bootstrap)"
if [[ -L "$HOME/.zshrc" ]]; then
  for f in .zshrc .zprofile .bashrc .profile .gitconfig .vimrc; do
    check "symlink: ~/$f" test -L "$HOME/$f"
  done
else
  echo "   (skipped — set DOTFILES_ROOT or run make bootstrap for symlink tests)"
fi
echo

echo "5. GPG_TTY handling"
# Correct behavior: in a non-TTY session GPG_TTY must be UNSET
# (a dummy like /dev/tty breaks pinentry). In a TTY session it may
# be set to the real tty device. Test both: source real platform.sh.
gpg_tty_val=$(bash -c '
  unset GPG_TTY
  source "'"$DOTFILES"'/shared/platform.sh" 2>/dev/null
  echo "${GPG_TTY:-<unset>}"
')
if [[ "$gpg_tty_val" == "<unset>" ]]; then
  pass "GPG_TTY unset in non-TTY session (correct)"
elif [[ "$gpg_tty_val" == /dev/* && -c "$gpg_tty_val" ]]; then
  pass "GPG_TTY set to a real tty device"
else
  fail "GPG_TTY wrong: [$gpg_tty_val]"
fi
echo ""

echo "6. Color aliases"
check "ls alias set in platform.sh" bash -c '
  grep -q "alias ls" '"$DOTFILES"'/shared/platform.sh
'
check "grep alias set in platform.sh" bash -c '
  grep -q "alias grep" '"$DOTFILES"'/shared/platform.sh
'
echo

echo "7. Shared functions"
check "log_info outputs message" bash -c '
  source '"$DOTFILES"'/shared/functions.sh
  out=$(log_info "hello")
  [[ "$out" == *"hello"* ]]
'
check "showfile works on existing file" bash -c '
  source '"$DOTFILES"'/shared/functions.sh
  out=$(showfile '"$DOTFILES"'/.zshrc)
  [[ "$out" == *"FILE:"* ]]
'
check "findfile returns results" bash -c '
  source '"$DOTFILES"'/shared/functions.sh
  out=$(findfile zshrc)
  [[ -n "$out" ]]
'
check "gitstat works in git repo" bash -c '
  source '"$DOTFILES"'/shared/functions.sh
  cd '"$DOTFILES"'
  out=$(gitstat)
  [[ "$out" == *"REPO:"* && "$out" == *"BRANCH:"* ]]
'
# Also verify shared functions load correctly under zsh
check "shared functions load in zsh" zsh -c '
  source '"$DOTFILES"'/shared/functions.sh
  out=$(log_info "zsh-test")
  [[ "$out" == *"zsh-test"* ]]
'
echo

echo "8. ZSH prompt"
# Regression: PROMPT is built by expanding $(short_pwd)/$(git_prompt_info)
# eagerly, so it must be REBUILT in precmd. A one-shot assignment at load time
# freezes the prompt on the startup directory for the life of the shell.
check "zsh PROMPT tracks cwd across cd" zsh -c '
  source "'"$DOTFILES"'/shared/functions.sh"
  source "'"$DOTFILES"'/shared/prompt.sh"
  _run_precmd() { local _h; for _h in $precmd_functions; do $_h; done; }
  cd /tmp && _run_precmd
  case "$PROMPT" in *"/tmp"*) ;; *) exit 1 ;; esac
  cd / && _run_precmd
  case "$PROMPT" in *"/tmp"*) exit 1 ;; esac
  exit 0
'
check "short_pwd truncates long paths" zsh -c '
  source '"$DOTFILES"'/shared/prompt.sh
  out=$(PWD="/a/very/long/path/that/exceeds/thirty/characters" short_pwd)
  [[ ${#out} -le 31 ]]
'
check "git_prompt_info returns branch in git repo" zsh -c '
  SHELL_CACHE_DIR=/tmp/dotfiles-test-$$
  source "'"$DOTFILES"'/shared/functions.sh"
  source "'"$DOTFILES"'/shared/prompt.sh"
  cd "'"$DOTFILES"'"
  out=$(git_prompt_info)
  # The cache directory does not exist at startup; the prompt must create it
  # on demand rather than fail the write (and print a redirection error).
  _had_dir=0
  [ -d /tmp/dotfiles-test-$$ ] && _had_dir=1
  rm -rf /tmp/dotfiles-test-$$
  # Pin the contract, not just non-emptiness: any output used to pass, so a
  # regression returning the cache key or an error string would too.
  [[ "$out" = " ($(_git_info_core))" && "$_had_dir" = 1 ]]
'
# PS1 is fully expanded when assigned; bash's promptvars would re-expand it and
# execute $(...) taken from a directory or branch name.
check "prompt.sh leaves bash promptvars off" bash -c '
  source "'"$DOTFILES"'/shared/prompt.sh"
  shopt -q promptvars && exit 1 || exit 0
'
echo

echo "9. Aliases"
check "install alias removed" bash -c '
  source '"$DOTFILES"'/shared/aliases.sh
  ! alias install >/dev/null 2>&1
'
check "update alias removed" bash -c '
  source '"$DOTFILES"'/shared/aliases.sh
  ! alias update >/dev/null 2>&1
'
check "sysinfo alias is generic" bash -c '
  source '"$DOTFILES"'/shared/aliases.sh
  out=$(alias sysinfo)
  [[ "$out" == *"OS:"* && "$out" != *"MacPorts"* ]]
'
check "mask hides short values entirely" bash -c '
  source '"$DOTFILES"'/shared/aliases.sh
  [ "$(mask abc123)" = "****" ]
'
check "mask shows 2+2 for medium values" bash -c '
  source '"$DOTFILES"'/shared/aliases.sh
  [ "$(mask abcdefghijkl)" = "ab****...****kl" ]
'
check "mask shows 4+4 for long values" bash -c '
  source '"$DOTFILES"'/shared/aliases.sh
  [ "$(mask abcdefghijklmnopqrst)" = "abcd****...****qrst" ]
'
check "mask reports empty input" bash -c '
  source '"$DOTFILES"'/shared/aliases.sh
  [ "$(mask)" = "(empty)" ]
'
echo

# The env.d module must add each existing directory exactly once and skip the
# missing ones. The old guard tested only ~/.local/bin, so with it absent the
# module prepended all three paths, existing or not, after platform.sh deduped.
check "user-local-bin adds only existing dirs, once each" bash -c '
  HOME="$(mktemp -d)"
  mkdir -p "$HOME/bin"
  # An earlier check may have loaded the module into the parent environment.
  unset DOTFILES_USER_LOCAL_BIN_LOADED
  PATH=/usr/bin:/bin
  source "'"$DOTFILES"'/shared/platform.sh"
  source "'"$DOTFILES"'/.config/env.d/user-local-bin.sh"
  case ":$PATH:" in *":$HOME/bin:"*) ;; *) exit 1 ;; esac
  [ "$(printf "%s\n" "$PATH" | tr ":" "\n" | grep -cx "$HOME/bin")" -eq 1 ] || exit 2
  case ":$PATH:" in *"$HOME/.local/bin:"*) exit 3 ;; esac
  rm -rf "$HOME"
'

# envinfo must survive a caller's set -u when SHELL is not exported.
check "envinfo is safe under set -u when SHELL is unset" bash -c '
  unset SHELL
  set -u
  source "'"$DOTFILES"'/shared/functions.sh"
  envinfo > /dev/null
'

# A live SSH agent the user configured must win over gpg-agent; gpg's socket is
# only a fallback. gpgconf is stubbed and the sockets are real socket files.
check "platform.sh keeps a live configured SSH agent" bash -c '
  _d="$(mktemp -d)"
  python3 -c "import socket; s=socket.socket(socket.AF_UNIX); s.bind(\"$_d/ours\")"
  python3 -c "import socket; s=socket.socket(socket.AF_UNIX); s.bind(\"$_d/gpg\")"
  gpgconf() { echo "$_d/gpg"; }
  export SSH_AUTH_SOCK="$_d/ours"
  source "'"$DOTFILES"'/shared/platform.sh"
  [ "$SSH_AUTH_SOCK" = "$_d/ours" ]
  _rc=$?
  rm -rf "$_d"
  exit $_rc
'
check "platform.sh falls back to the gpg socket when SSH_AUTH_SOCK is unset" bash -c '
  _d="$(mktemp -d)"
  python3 -c "import socket; s=socket.socket(socket.AF_UNIX); s.bind(\"$_d/gpg\")"
  gpgconf() { echo "$_d/gpg"; }
  unset SSH_AUTH_SOCK
  source "'"$DOTFILES"'/shared/platform.sh"
  [ "$SSH_AUTH_SOCK" = "$_d/gpg" ]
  _rc=$?
  rm -rf "$_d"
  exit $_rc
'

TOTAL=$((PASSED + FAILED))
echo "────────────────────────────────"
echo "Total: $TOTAL  Passed: $PASSED  Failed: $FAILED"
[[ $FAILED -eq 0 ]] && echo "All tests passed!" && exit 0 || {
  echo "WARN: $FAILED test(s) failed."
  exit 1
}
