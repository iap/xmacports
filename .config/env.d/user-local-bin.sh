#!/bin/sh
# Ensure user-local bins are available in shells that do not inherit a login profile.

if [ -n "${DOTFILES_USER_LOCAL_BIN_LOADED:-}" ]; then
  return 0 2> /dev/null || exit 0
fi
export DOTFILES_USER_LOCAL_BIN_LOADED=1

# Each directory is handled on its own: the old guard tested ONLY ~/.local/bin,
# so it no-opped when that existed even if the others were missing, and
# re-prepended all three (after platform.sh's dedupe) when it did not.
if command -v path_prepend > /dev/null 2>&1; then
  # path_prepend already skips missing dirs, moves an entry to the front and
  # cannot duplicate it.
  path_prepend "${HOME}/.local/share/mise/shims"
  path_prepend "${HOME}/.local/bin"
  path_prepend "${HOME}/bin"
else
  # Fallback for shells where platform.sh was not loaded.
  for _dir in "${HOME}/.local/share/mise/shims" "${HOME}/.local/bin" "${HOME}/bin"; do
    [ -d "$_dir" ] || continue
    case ":${PATH:-}:" in
      *":$_dir:"*) ;;
      *) export PATH="$_dir:${PATH:-}" ;;
    esac
  done
  unset _dir
fi
