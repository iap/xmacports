#!/bin/bash
set -eu

DOTFILES_ROOT="${DOTFILES_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

FAILED=0

echo ""
echo "1. Platform Detection Tests"
# Call the REAL functions from platform.sh and compare with uname, instead of
# echoing PASS for a hand-written comparison that never touches the code.
_os="$(uname -s)"
_is_macos=$(bash -c "source '$DOTFILES_ROOT/shared/platform.sh'; is_macos && echo 1 || echo 0")
_is_linux=$(bash -c "source '$DOTFILES_ROOT/shared/platform.sh'; is_linux && echo 1 || echo 0")
_check_platform() { # name expected actual
  if [[ "$2" == "$3" ]]; then
    echo "   - PASS: $1 ($3)"
  else
    echo "   - FAIL: $1 (got $3, want $2)"
    FAILED=$((FAILED + 1))
  fi
}
case "$_os" in
  Darwin)
    _check_platform is_macos 1 "$_is_macos"
    _check_platform is_linux 0 "$_is_linux"
    ;;
  Linux)
    _check_platform is_linux 1 "$_is_linux"
    _check_platform is_macos 0 "$_is_macos"
    ;;
  *)
    echo "   - SKIP: platform $_os not covered"
    ;;
esac

echo ""
echo "2. False Positive Prevention"

if [[ "$(uname -s)" == "Linux" ]]; then
  echo "   - SKIP: package-manager path checks removed"
else
  echo "   - SKIP: macOS-specific package-manager checks removed"
fi

echo ""
echo "3. PATH Integrity"
# Source platform.sh with a known baseline PATH to verify it adds user bins.
test_path=$(PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/usr/local/sbin" \
  bash -c "source '$DOTFILES_ROOT/shared/platform.sh'; echo \$PATH")

PATH_COUNT=$(echo "$test_path" | tr ":" "\n" | sort | uniq -d | wc -l | tr -d " ")
if [[ "$PATH_COUNT" -eq 0 ]]; then
  echo "   - PASS: No duplicate PATH entries after platform.sh"
else
  echo "   - FAIL: Duplicate PATH entries found: $PATH_COUNT"
  FAILED=$((FAILED + 1))
fi

if [[ ":$test_path:" == *":$HOME/bin:"* ]] && [[ ":$test_path:" == *":$HOME/.local/bin:"* ]]; then
  echo "   - PASS: User bin directories added by platform.sh"
else
  echo "   - FAIL: User bin directories missing after platform.sh load"
  echo "   - PATH: $test_path"
  FAILED=$((FAILED + 1))
fi

echo ""
echo "4. Required Tool Availability"

for tool in ls grep sed curl; do
  if command -v "$tool" > /dev/null 2>&1; then
    echo "   - PASS: $tool available"
  else
    echo "   - FAIL: $tool missing"
    FAILED=$((FAILED + 1))
  fi
done

echo ""
echo "5. XDG Directory Compliance"
# Source platform.sh so XDG vars are set.
XDG_PATH=$(bash -c "source '$DOTFILES_ROOT/shared/platform.sh'; env" | grep -E "^XDG_")
for var in XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME; do
  val=$(echo "$XDG_PATH" | grep "^${var}=" | cut -d= -f2-)
  if [[ -n "$val" ]]; then
    echo "   - PASS: $val"
  else
    echo "   - FAIL: $var not set after sourcing platform.sh"
    FAILED=$((FAILED + 1))
  fi
done

if [[ $FAILED -eq 0 ]]; then
  echo ""
  echo "6. SOPS + age Secret Store"

  if [[ -f "$DOTFILES_ROOT/.sops.yaml" ]]; then
    echo "   - .sops.yaml present"
    if grep -qE "age: +age1" "$DOTFILES_ROOT/.sops.yaml"; then
      echo "   - age public key configured"
    else
      echo "   - WARN: age public key looks like placeholder"
    fi
  else
    echo "   - SKIP: .sops.yaml absent"
  fi

  if [[ -f "$DOTFILES_ROOT/secrets/secrets.enc.yaml" ]]; then
    echo "   - secrets.enc.yaml present"
    if command -v sops > /dev/null 2>&1; then
      AGE_KEY_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/sops/age"
      if [[ -f "$AGE_KEY_DIR/keys.txt" ]] && command -v age > /dev/null 2>&1; then
        EXTRACTED_KEY=$(age-keygen -y "$AGE_KEY_DIR/keys.txt" 2> /dev/null | grep -E "^age1" | head -1)
        PUBLIC_KEY=$(grep -E "age: +age1" "$DOTFILES_ROOT/.sops.yaml" | sed "s/.*age: *//" | tr -d " ")
        if [[ "$PUBLIC_KEY" = "$EXTRACTED_KEY" ]]; then
          if sops -d "$DOTFILES_ROOT/secrets/secrets.enc.yaml" > /dev/null 2>&1; then
            echo "   - secrets.enc.yaml decrypts successfully"
          else
            echo "   - FAIL: secrets.enc.yaml failed to decrypt"
            FAILED=$((FAILED + 1))
          fi
        else
          echo "   - SKIP: age private key does not match encrypted file (different keypair in CI)"
        fi
      else
        echo "   - SKIP: age private key not available for decryption test"
      fi
    else
      echo "   - SKIP: sops not installed"
    fi
  else
    echo "   - SKIP: secrets.enc.yaml absent"
  fi

  AGE_KEY_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/sops/age"
  if [[ -f "$AGE_KEY_DIR/keys.txt" ]]; then
    echo "   - Private age key found"
  else
    echo "   - SKIP: age private key not yet generated (run make secrets-init)"
  fi

  if [[ $FAILED -eq 0 ]]; then
    echo "=== ALL TESTS PASSED ==="
    exit 0
  else
    echo "=== $FAILED TEST(S) FAILED ==="
    exit 1
  fi
else
  echo "=== $FAILED TEST(S) FAILED ==="
  exit 1
fi
