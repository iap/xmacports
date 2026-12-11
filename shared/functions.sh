#!/bin/bash
# Shared functions — sources unified platform.sh for platform detection

# NOTE: no top-level `set -u` — this file is *sourced* into interactive shells,
# so shell options set here leak into the user's session. All variable reads
# below use ${VAR:-} defaults and stay safe under a caller's `set -u`.

# Resolve the dotfiles root. .bashrc/.zshrc may source this module directly in
# an interactive NON-login shell, where .profile never ran and DOTFILES_ROOT is
# unset — without this default the loads below silently no-op and the shell
# comes up with no platform/PATH/secrets at all.
: "${DOTFILES_ROOT:=$HOME/.dotfiles}"

# Load platform detection and environment from the single source of truth
if [[ -f "$DOTFILES_ROOT/shared/platform.sh" ]]; then
  source "$DOTFILES_ROOT/shared/platform.sh"
fi

# Load secret management (SOPS + age) from its own module
if [[ -f "$DOTFILES_ROOT/shared/secrets.sh" ]]; then
  source "$DOTFILES_ROOT/shared/secrets.sh"
fi

mkcd() {
  [ $# -ge 1 ] || {
    echo "Usage: mkcd <dir>" >&2
    return 1
  }
  mkdir -p "$1" && cd "$1" || return
}

log_info() {
  echo "[$(date '+%H:%M:%S')] $1"
}

log_warn() {
  echo "[$(date '+%H:%M:%S')] WARNING: $1" >&2
}

verify_gpg_ssh() {
  if ! command -v gpg > /dev/null 2>&1; then
    log_warn "GPG not found, SSH authentication may not work"
    return 1
  fi
  if [ -z "${SSH_AUTH_SOCK:-}" ] || [ ! -S "$SSH_AUTH_SOCK" ]; then
    log_warn "GPG agent SSH socket not available"
    return 1
  fi
  log_info "GPG-SSH integration verified"
}

temp_check() {
  if ! is_macos; then
    echo "temp_check is macOS only"
    return 1
  fi
  if command -v powermetrics > /dev/null 2>&1; then
    sudo powermetrics --samplers smc_temp -n 1 2> /dev/null | grep -i temp || echo "Temperature monitoring unavailable"
  else
    echo "powermetrics not available"
  fi
}

battery_status() {
  if ! is_macos; then
    echo "battery_status is macOS only"
    return 1
  fi
  if command -v pmset > /dev/null 2>&1; then
    pmset -g batt | grep -v "No estimate"
  else
    echo "pmset not available"
  fi
}

context() {
  echo "DIR: $(pwd)"
  echo "FILES: $(find . -maxdepth 1 -type f | wc -l | tr -d ' ')"
  if git rev-parse --git-dir > /dev/null 2>&1; then
    local _ctx_branch
    _ctx_branch=$(git branch --show-current 2> /dev/null) || true
    [ -z "$_ctx_branch" ] && _ctx_branch=$(git rev-parse --short HEAD 2> /dev/null) || true
    echo "GIT: $_ctx_branch ($(git status --porcelain | wc -l | tr -d ' ') changes)"
  fi
}

showfile() {
  local file="${1:-}"
  if [ -z "$file" ] || [ ! -f "$file" ]; then
    echo "Usage: showfile <filename>"
    return 1
  fi
  local size
  size=$(stat -c %s "$file" 2> /dev/null || stat -f %z "$file" 2> /dev/null || echo '?')
  echo "FILE: $file ($size bytes)"
  cat "$file"
}

findfile() {
  if [ -z "${1:-}" ]; then
    echo "Usage: findfile <pattern>"
    return 1
  fi
  find . -name "*${1}*" -type f 2> /dev/null | head -10
}

gitstat() {
  if ! git rev-parse --git-dir > /dev/null 2>&1; then
    echo "Not a git repository"
    return 1
  fi
  local root changes _stat_branch
  root="$(git rev-parse --show-toplevel)"
  changes="$(git status --porcelain)"
  _stat_branch=$(git branch --show-current 2> /dev/null) || true
  [ -z "$_stat_branch" ] && _stat_branch=$(git rev-parse --short HEAD 2> /dev/null) || true
  echo "REPO: $(basename "$root")"
  echo "BRANCH: $_stat_branch"
  echo "CHANGES: $(echo "$changes" | grep -c . 2> /dev/null || true)"
  if [ -n "$changes" ]; then
    echo "$changes" | head -5
  fi
}

envinfo() {
  if is_macos; then
    echo "OS: $(sw_vers -productVersion)"
    echo "MACPORTS: $(port version 2> /dev/null | head -1 || echo 'not bootstrapped')"
  else
    echo "OS: $(uname -sr)"
  fi
  echo "SHELL: ${SHELL:-}"
  echo "GIT: $(git --version 2> /dev/null | cut -d' ' -f3 || echo 'not bootstrapped')"
}

_git_info_core() {
  git rev-parse --git-dir > /dev/null 2>&1 || return 1
  local branch mark
  # git branch --show-current returns empty (but exit 0) in detached HEAD
  # (e.g. GitLab CI). Assign first, then fall back to short SHA if empty.
  branch=$(git branch --show-current 2> /dev/null) || true
  [ -z "$branch" ] && branch=$(git rev-parse --short HEAD 2> /dev/null) || true
  git diff --quiet 2> /dev/null || mark="±"
  [ -z "$mark" ] && { git diff --cached --quiet 2> /dev/null || mark="+"; }
  printf '%s%s' "$branch" "$mark"
}

git_info() {
  _git_info_core
}

unlock_gpg() {
  echo "Unlocking GPG key..."
  echo "test" | gpg --clearsign > /dev/null 2>&1 && echo "✅ GPG key unlocked" || echo "❌ Failed to unlock"
}

randomize_mac() {
  if ! is_macos; then
    echo "randomize_mac is macOS only"
    return 1
  fi
  local interface="${1:-en0}"
  if [ "$(id -u)" -eq 0 ]; then
    local new_mac
    new_mac=$(openssl rand -hex 6 | sed 's/\(..\)/\1:/g; s/.$//')
    ifconfig "$interface" ether "$new_mac"
    echo "MAC randomized: $new_mac"
  else
    echo "Requires sudo: sudo randomize_mac"
  fi
}

check_privacy() {
  if is_macos; then
    echo "WiFi MAC: $(ifconfig en0 2> /dev/null | grep ether | awk '{print $2}' || echo 'N/A')"
    echo "Private Address: $(system_profiler SPAirPortDataType 2> /dev/null | grep -q 'Private' && echo 'Enabled' || echo 'Check System Settings')"
  else
    echo "WiFi MAC: $(ip link show 2> /dev/null | awk '/ether/{print $2}' | head -1 || echo 'N/A')"
  fi
  echo "Telemetry Blocking: $(env | grep -cE '^(TELEMETRY|DO_NOT_TRACK|ANALYTICS|DISABLE_TELEMETRY|NO_UPDATE_NOTIFIER|NEXT_TELEMETRY_DISABLED|DOTNET_CLI_TELEMETRY_OPTOUT|HOMEBREW_NO_ANALYTICS)=' || true) variables set"
  echo "Network Connections (current user): $(lsof -i 2> /dev/null | wc -l | tr -d ' ') active"
}
