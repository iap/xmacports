#!/bin/bash
# Unified shell prompt — shared logic, per-shell renderers.
# Sourced by .zshrc (via shared/*.sh and .zshrc.d/prompt.sh) and by .bashrc.
# Color is applied in the renderer so the core stays shell-agnostic.

# NOTE: no top-level `set -u` — this file is *sourced* into interactive shells,
# so shell options set here leak into the user's session. All variable reads
# below use ${VAR:-} defaults and stay safe under a caller's `set -u`.

if [[ -n "${DOTFILES_PROMPT_LOADED:-}" ]]; then
  return 0
fi
DOTFILES_PROMPT_LOADED=1

# --- shared, color-free core ---

short_pwd() {
  local pwd_length=25
  local current_pwd="${PWD/#$HOME/~}"
  if [[ ${#current_pwd} -gt $pwd_length ]]; then
    # ${#current_pwd}-N, not ${current_pwd: -N}: a negative substring offset is
    # a bash 4.2 feature and macOS ships bash 3.2.
    echo "...${current_pwd:${#current_pwd}-$pwd_length}"
  else
    echo "$current_pwd"
  fi
}

# Git status is provided by shared/functions.sh/_git_info_core.
# Keep prompt.sh shell-agnostic and avoid duplicating core git logic.
# A bare `command -v` also matches a PATH binary of the same name, which would
# then run inside the prompt. Require a shell function in both bash and zsh
# (`type` prints "is a function" / "is a shell function" for functions only).
if ! type _git_info_core 2> /dev/null | grep -q function; then
  if [[ -f "${DOTFILES_ROOT:-$HOME/.dotfiles}/shared/functions.sh" ]]; then
    source "${DOTFILES_ROOT:-$HOME/.dotfiles}/shared/functions.sh"
  fi
fi

git_prompt_info() {
  local dir_hash
  if command -v sha256sum > /dev/null 2>&1; then
    dir_hash="$(printf '%s' "$PWD" | sha256sum | cut -c1-16)"
  elif command -v shasum > /dev/null 2>&1; then
    dir_hash="$(printf '%s' "$PWD" | shasum -a 256 2> /dev/null | cut -c1-16)"
  else
    dir_hash="$(printf '%s' "$PWD" | cksum | cut -c1-16)"
  fi
  local cache_file="${SHELL_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/shell}/git_status_${dir_hash}"
  local cache_timeout="${GIT_PROMPT_CACHE_TIMEOUT:-5}"

  local cache_mtime=0
  if [[ -f "$cache_file" ]]; then
    # GNU stat -f means --file-system and EXITS 0, so the `|| stat -c`
    # fallback never fires on Linux. Detect the implementation (matches
    # scripts/audit.sh and tests/test-bootstrap.sh).
    if stat --version > /dev/null 2>&1; then
      cache_mtime=$(stat -c %Y "$cache_file" 2> /dev/null || echo 0)
    else
      cache_mtime=$(stat -f %m "$cache_file" 2> /dev/null || echo 0)
    fi
  fi
  if [[ -f "$cache_file" ]] && [[ $(($(date +%s) - cache_mtime)) -lt $cache_timeout ]]; then
    cat "$cache_file" 2> /dev/null && return
  fi

  git rev-parse --git-dir > /dev/null 2>&1 || {
    rm -f "$cache_file"
    return
  }

  local info
  info=$(_git_info_core)
  if [[ -z "$info" ]]; then
    rm -f "$cache_file"
    return
  fi
  local result=" (${info})"
  # The cache directory is created on demand: it often does not exist yet, and
  # the write below used to fail silently in that case (and print a zsh
  # redirection error, because the failing > is processed before 2> /dev/null).
  local cache_dir="${cache_file%/*}"
  [[ -d "$cache_dir" ]] || mkdir -p "$cache_dir" 2> /dev/null || true
  # Publish atomically: another shell in the same directory (tmux pane, split
  # terminal) may be reading the cache while this one writes, and a plain
  # truncate-and-write lets it read a half-written file.
  local tmp_cache="${cache_file}.$$"
  if echo "$result" > "$tmp_cache" 2> /dev/null; then
    mv -f "$tmp_cache" "$cache_file" 2> /dev/null || rm -f "$tmp_cache" 2> /dev/null
  fi
  echo "$result"
}

# --- per-shell renderers ---

_prompt_render_zsh() {
  local last_exit="$1"
  local exit_prefix=""
  [[ $last_exit -ne 0 ]] && exit_prefix="%F{red}[${last_exit}]%f "
  echo "${exit_prefix}%F{cyan}$(short_pwd)%f$(git_prompt_info) %F{green}❯%f "
}

_prompt_render_bash() {
  local exit_code=$?
  local RED=$'\e[0;31m' GREEN=$'\e[0;32m' CYAN=$'\e[0;36m' RESET=$'\e[0m'
  local exit_prefix=""
  [[ $exit_code -ne 0 ]] && exit_prefix="${RED}[${exit_code}]${RESET} "
  PS1="${exit_prefix}${CYAN}$(short_pwd)${RESET}$(git_prompt_info) ${GREEN}❯${RESET} "
}

# --- wire it up per shell ---

if [[ -n "${ZSH_VERSION:-}" ]]; then
  # The renderer below expands the prompt eagerly, so the prompt string is
  # final text. PROMPT_SUBST would re-expand it at display time and execute
  # $(...) embedded in a directory or git branch name - both are strings an
  # attacker can control. Unset here as well as in .zshrc because .zshrc sets
  # its options AFTER sourcing this file, so a re-added `setopt` must not win.
  unsetopt PROMPT_SUBST 2> /dev/null
  autoload -Uz colors 2> /dev/null && colors
  RPROMPT='%F{cyan}%D{%H:%M}%f'
  # PROMPT must be REBUILT every prompt, not assigned once at load: the
  # renderer expands $(short_pwd)/$(git_prompt_info) eagerly, and the result
  # contains no live substitution, so a one-shot assignment freezes the prompt
  # at the startup directory and its git branch forever.
  # Appended to precmd_functions rather than defining a plain precmd(): a plain
  # function replaces an earlier hook, and a later hook replaces it in turn.
  _dotfiles_precmd() {
    _prompt_last_exit=$?
    [[ ${COLUMNS:-0} -gt 80 && -t 1 ]] && echo
    PROMPT="$(_prompt_render_zsh "$_prompt_last_exit")"
  }
  precmd_functions+=(_dotfiles_precmd)
  _prompt_last_exit=0
  PROMPT="$(_prompt_render_zsh 0)"
elif [[ -n "${BASH_VERSION:-}" ]]; then
  # Same reasoning as the zsh branch: PS1 is fully expanded when it is
  # assigned, and bash's `promptvars` would otherwise expand it again, running
  # $(...) that came from a directory or branch name. Only PS1 is affected.
  shopt -u promptvars 2> /dev/null
  if [[ -t 1 ]]; then
    PROMPT_COMMAND="_prompt_render_bash${PROMPT_COMMAND:+; ${PROMPT_COMMAND}}"
  fi
fi
