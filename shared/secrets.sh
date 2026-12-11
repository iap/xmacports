#!/bin/bash
# Secret management — SOPS + age backend.
# Secrets are encrypted with age and stored in secrets/secrets.enc.yaml.
# The decrypted working copy lives in secrets/secrets.yaml (gitignored).
# Never export secrets at shell startup; fetch on demand only.
# Private age key: ~/.config/sops/age/keys.txt (never commit)

# Precondition: platform.sh should be loaded before this file so DOTFILES_ROOT
# and shared helpers like log_warn/log_info are available.

# NOTE: no top-level `set -u` — this file is *sourced* into interactive shells,
# so shell options set here leak into the user's session. All variable reads
# below use ${VAR:-} defaults and stay safe under a caller's `set -u`.

if [[ -n "${DOTFILES_SECRETS_LOADED:-}" ]]; then
  return 0
fi
DOTFILES_SECRETS_LOADED=1

# sops picks its own platform default key location (~/Library/Application
# Support/sops/age/keys.txt on macOS) unless pointed elsewhere. The repo's
# canonical key path is the XDG one (see scripts/secrets-init.sh). Set the env
# var lazily at each sops call site (_ensure_sops_age_key_file below) so shells
# that never touch secrets don't carry the export; bare `sops` calls outside
# these helpers still miss the XDG key on macOS — use `secret`/`make secrets-*`.
_ensure_sops_age_key_file() {
  export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt}"
}

SECRET_PARSE_PY="${DOTFILES_ROOT:-$HOME/.dotfiles}/scripts/secret-parse.py"

_SECRETS_ENC_FILE="${DOTFILES_ROOT:-$HOME/.dotfiles}/secrets/secrets.enc.yaml"
_SECRETS_PLAIN_FILE="${DOTFILES_ROOT:-$HOME/.dotfiles}/secrets/secrets.yaml"
_SECRETS_CACHE=""

_sops_available() {
  command -v sops > /dev/null 2>&1
}

_sops_decrypt() {
  if ! _sops_available; then
    log_warn "sops not found; install sops to use secret management"
    return 1
  fi
  if [ ! -f "$_SECRETS_ENC_FILE" ]; then
    log_warn "encrypted secrets file not found: $_SECRETS_ENC_FILE"
    return 1
  fi
  _ensure_sops_age_key_file
  sops -d "$_SECRETS_ENC_FILE" 2> /dev/null
}

_sops_encrypt() {
  if ! _sops_available; then
    log_warn "sops not found; install sops first"
    return 1
  fi
  if [ ! -f "$_SECRETS_PLAIN_FILE" ]; then
    log_warn "plaintext secrets file not found: $_SECRETS_PLAIN_FILE"
    return 1
  fi
  local lockdir="${XDG_RUNTIME_DIR:-/tmp}/.dotfiles-secrets-encrypt.lockdir"
  # Save any EXIT trap the interactive shell already had (direnv, tmux, user
  # config) and put it back on every return path. Installing ours and later
  # `trap - EXIT` deleted theirs. The path is expanded INTO the trap string:
  # $lockdir is local, so by shell-exit time it no longer exists and the trap
  # would be a no-op.
  local _prev_exit_trap
  _prev_exit_trap=$(trap -p EXIT)
  # shellcheck disable=SC2064 # expand NOW on purpose: $lockdir is local and gone at exit
  trap "rmdir \"$lockdir\" 2> /dev/null || true" EXIT
  local waited=0
  while ! mkdir "$lockdir" 2> /dev/null; do
    sleep 0.1
    waited=$((waited + 1))
    if [ "$waited" -ge 50 ]; then
      log_warn "timeout waiting for secrets encrypt lock"
      trap - EXIT
      if [ -n "$_prev_exit_trap" ]; then eval "$_prev_exit_trap"; fi
      return 1
    fi
  done
  _ensure_sops_age_key_file
  sops encrypt --output "$_SECRETS_ENC_FILE" "$_SECRETS_PLAIN_FILE" 2> /dev/null
  local rc=$?
  rmdir "$lockdir" 2> /dev/null || true
  trap - EXIT
  if [ -n "$_prev_exit_trap" ]; then eval "$_prev_exit_trap"; fi
  return "$rc"
}

_secrets_cache_get() {
  # Drop the cache when the encrypted store changes on disk (git pull, a
  # rotated key, another shell running secrets_decrypt). A cache that lived for
  # the whole shell session could keep serving a credential that was rotated.
  local stamp=""
  if [ -f "$_SECRETS_ENC_FILE" ]; then
    if stat --version > /dev/null 2>&1; then
      stamp=$(stat -c '%Y:%s' "$_SECRETS_ENC_FILE" 2> /dev/null || true)
    else
      stamp=$(stat -f '%m:%z' "$_SECRETS_ENC_FILE" 2> /dev/null || true)
    fi
  fi
  if [ -n "$stamp" ] && [ "$stamp" != "${_SECRETS_CACHE_STAMP:-}" ]; then
    _SECRETS_CACHE=""
  fi
  _SECRETS_CACHE_STAMP="$stamp"
  if [ -z "${_SECRETS_CACHE:-}" ]; then
    _SECRETS_CACHE=$(_sops_decrypt) || {
      log_warn "secret store unavailable (decrypt failed)"
      return 1
    }
  fi
  printf '%s' "$_SECRETS_CACHE"
}

_secrets_cache_reset() {
  _SECRETS_CACHE=""
}

_validate_secret_name() {
  local name="$1"
  case "$name" in
    *[!a-zA-Z0-9_-]*)
      log_warn "invalid secret name: $name (only [a-zA-Z0-9_-] allowed)"
      return 1
      ;;
  esac
  return 0
}

_secret_yaml() {
  command -v python3 > /dev/null 2>&1 || {
    log_warn "python3 not found; cannot parse secrets"
    return 1
  }
  [ -f "$SECRET_PARSE_PY" ] || {
    log_warn "secret-parse.py not found at $SECRET_PARSE_PY"
    return 1
  }
  _secrets_cache_get || return 1
}

# Fetch a secret by key from the encrypted SOPS store.
# Usage: secret <key> [namespace]
secret() {
  if [ $# -lt 1 ] || [ -z "${1:-}" ]; then
    echo "Usage: secret <key> [namespace]" >&2
    return 1
  fi
  local key="${1:-}" ns="${2:-dotfiles}" yaml
  _validate_secret_name "$key" || return 1
  _validate_secret_name "$ns" || return 1

  yaml=$(_secret_yaml) || return 1
  printf '%s' "$yaml" | python3 "$SECRET_PARSE_PY" get "$ns" "$key" 2> /dev/null || {
    log_warn "secret $ns.$key not found"
    return 1
  }
}

# Run a command with a secret scoped as an env var for that process only.
# The secret is never exported to the shell environment.
# Usage: with_secret ENV_VAR_NAME=<key> [namespace] -- <command> [args...]
# Example: with_secret GITHUB_TOKEN=github_token -- gh repo list
with_secret() {
  if [ $# -lt 2 ]; then
    echo "Usage: with_secret ENV_VAR=key [namespace] -- command [args...]" >&2
    return 1
  fi
  local assignment="$1"
  shift
  local env_var key ns="dotfiles"
  env_var="${assignment%%=*}"
  key="${assignment#*=}"

  if [ "${1:-}" != "--" ] && [ -n "${1:-}" ]; then
    ns="$1"
    shift
  fi
  [ "${1:-}" = "--" ] && shift

  if [ -z "$env_var" ] || [ -z "$key" ] || [ -z "${1:-}" ]; then
    echo "Usage: with_secret ENV_VAR=key [namespace] -- command [args...]" >&2
    return 1
  fi

  local value
  value=$(secret "$key" "$ns") || return 1
  env "$env_var=$value" "$@"
}

# List all top-level namespaces and keys in the encrypted store.
# Usage: secret_list [namespace]
secret_list() {
  local ns="${1:-}" yaml
  yaml=$(_secret_yaml) || return 1
  printf '%s' "$yaml" | python3 "$SECRET_PARSE_PY" list "$ns" 2> /dev/null
}

# Edit the decrypted secrets file in the configured editor.
# Usage: secrets_edit
secrets_edit() {
  if ! _sops_available; then
    log_warn "sops not found; install sops first"
    return 1
  fi
  if [ ! -f "$_SECRETS_ENC_FILE" ]; then
    log_warn "encrypted secrets file not found; run 'make secrets-init' first"
    return 1
  fi
  _ensure_sops_age_key_file
  sops "$_SECRETS_ENC_FILE"
}

# Decrypt secrets to the working copy file.
# Usage: secrets_decrypt
_validate_yaml() {
  if ! printf '%s' "$1" | python3 "$SECRET_PARSE_PY" list > /dev/null 2>&1; then
    log_warn "decrypted secrets are not valid YAML; aborting"
    return 1
  fi
}

secrets_decrypt() {
  if ! _sops_available; then
    log_warn "sops not found; install sops first"
    return 1
  fi
  local decrypted
  decrypted=$(_sops_decrypt) || return 1
  [ -z "$decrypted" ] && {
    log_warn "secret store returned empty value"
    return 1
  }
  _validate_yaml "$decrypted" || return 1
  # Create the plaintext working copy with a tight umask scoped to a subshell
  # so the temp file and the file moved into place are never group/world-
  # readable, even briefly. Setting the umask in the function body would leak
  # into the interactive session and silently tighten every later file create.
  local tmp_file="$_SECRETS_PLAIN_FILE.$$.tmp"
  (
    umask 077
    printf '%s' "$decrypted" > "$tmp_file"
  ) || {
    rm -f "$tmp_file" 2> /dev/null || true
    log_warn "failed to write decrypted secrets"
    return 1
  }
  mv -f "$tmp_file" "$_SECRETS_PLAIN_FILE" 2> /dev/null || {
    rm -f "$tmp_file" 2> /dev/null || true
    log_warn "failed to move decrypted secrets into place"
    return 1
  }
  chmod 600 "$_SECRETS_PLAIN_FILE"
  log_info "decrypted secrets -> $_SECRETS_PLAIN_FILE"
}

# Encrypt the working copy back to the committed encrypted file.
# Usage: secrets_encrypt
secrets_encrypt() {
  if ! _sops_available; then
    log_warn "sops not found; install sops first"
    return 1
  fi
  if [ ! -f "$_SECRETS_PLAIN_FILE" ]; then
    log_warn "plaintext secrets file not found: $_SECRETS_PLAIN_FILE"
    return 1
  fi
  _sops_encrypt || {
    log_warn "failed to encrypt secrets; ciphertext not updated"
    return 1
  }
  _secrets_cache_reset
  log_info "encrypted secrets -> $_SECRETS_ENC_FILE"
}
