#!/bin/bash
# Secret management tests (SOPS + age)
# shellcheck disable=SC2015

set -u

DOTFILES_ROOT="${DOTFILES_ROOT:-$HOME/.dotfiles}"
export DOTFILES_ROOT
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

# .sops.yaml may list multiple comma-separated age recipients (primary +
# recovery). Check membership instead of string equality so adding recipients
# doesn't silently skip the keypair/decrypt checks.
_sops_has_recipient() {
  printf '%s\n' "$1" | tr ',' '\n' | grep -qxF "$2"
}

echo "SOPS + age Secret Management Tests"
date '+%Y-%m-%d %H:%M:%S'
echo

echo "1. Prerequisites"
check "sops is installed" command -v sops
check "age is installed" command -v age
check "python3 is installed" command -v python3
echo

echo "2. File structure"
check "secrets/enc.yaml exists" test -f "$DOTFILES_ROOT/secrets/secrets.enc.yaml"
check "secrets.yaml is gitignored" grep -q "secrets/secrets.yaml" "$DOTFILES_ROOT/.gitignore" 2> /dev/null
check ".sops.yaml exists" test -f "$DOTFILES_ROOT/.sops.yaml"
echo

echo "3. SOPS configuration"
if [ -f "$DOTFILES_ROOT/.sops.yaml" ]; then
  check "age public key is present in .sops.yaml" grep -qE 'age: +age1' "$DOTFILES_ROOT/.sops.yaml"
  check "path_regex matches secrets/enc.yaml" grep -q 'path_regex:.*enc' "$DOTFILES_ROOT/.sops.yaml"
  PUBLIC_KEY=$(grep -E 'age: +age1' "$DOTFILES_ROOT/.sops.yaml" | sed 's/.*age: *//' | tr -d ' ')
  if command -v age > /dev/null 2>&1; then
    AGE_KEYS_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt"
    if [ -f "$AGE_KEYS_FILE" ]; then
      EXTRACTED_KEY=$(age-keygen -y "$AGE_KEYS_FILE" 2> /dev/null | grep -E '^age1' | head -1)
      if _sops_has_recipient "$PUBLIC_KEY" "$EXTRACTED_KEY"; then
        pass "public key in .sops.yaml matches local age keypair"
      else
        echo "   SKIP: public key in .sops.yaml doesn't match local age keypair (different keypair in CI)"
      fi
    else
      echo "   SKIP: age private key not found at $AGE_KEYS_FILE"
    fi
  fi
else
  echo "   SKIP: .sops.yaml absent"
fi
echo

echo "4. Encrypted file integrity"
if [ -f "$DOTFILES_ROOT/secrets/secrets.enc.yaml" ] && command -v sops > /dev/null 2>&1; then
  # Check if the local age private key matches the one used for encryption
  AGE_KEYS_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt"
  # Point sops at the key the test already located; without this, sops falls
  # back to its platform default (macOS: ~/Library/Application Support/sops/)
  # and the decrypt check fails even though the keypair is valid.
  export SOPS_AGE_KEY_FILE="$AGE_KEYS_FILE"
  if [ -f "$AGE_KEYS_FILE" ] && command -v age > /dev/null 2>&1; then
    EXTRACTED_KEY=$(age-keygen -y "$AGE_KEYS_FILE" 2> /dev/null | grep -E '^age1' | head -1)
    PUBLIC_KEY=$(grep -E 'age: +age1' "$DOTFILES_ROOT/.sops.yaml" | sed 's/.*age: *//' | tr -d ' ')
    if _sops_has_recipient "$PUBLIC_KEY" "$EXTRACTED_KEY"; then
      # Redirects/pipes below belong to the sops commands, NOT to the check
      # wrapper — attaching them to `check` used to swallow the PASS lines.
      _decrypt_ok() {
        sops -d "$DOTFILES_ROOT/secrets/secrets.enc.yaml" > /dev/null 2>&1
      }
      _decrypt_valid_yaml() {
        sops -d "$DOTFILES_ROOT/secrets/secrets.enc.yaml" 2> /dev/null | python3 -c 'import sys,yaml; yaml.safe_load(sys.stdin)' 2> /dev/null
      }
      check "secrets.enc.yaml decrypts without error" _decrypt_ok
      check "secrets.enc.yaml contains valid YAML when decrypted" _decrypt_valid_yaml
    else
      echo "   SKIP: local age keypair is not a recipient of the encrypted file (different keypair in CI)"
    fi
  else
    echo "   SKIP: sops or age private key missing"
  fi
else
  echo "   SKIP: sops or encrypted file missing"
fi
echo

echo "5. Secret functions"
if [ -f "$DOTFILES_ROOT/shared/functions.sh" ]; then
  check "secret function is defined" bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && declare -f secret > /dev/null"
  check "secret_list function is defined" bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && declare -f secret_list > /dev/null"
  check "with_secret function is defined" bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && declare -f with_secret > /dev/null"
  check "secrets_decrypt function is defined" bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && declare -f secrets_decrypt > /dev/null"
  check "secrets_encrypt function is defined" bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && declare -f secrets_encrypt > /dev/null"
  check "secrets_edit function is defined" bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && declare -f secrets_edit > /dev/null"
else
  echo "   SKIP: shared/functions.sh absent"
fi
echo

echo "6. with_secret quoting"
if [ -f "$DOTFILES_ROOT/shared/secrets.sh" ]; then
  check "with_secret preserves spaces in secret value" bash -c '
    set -u
    source "$DOTFILES_ROOT/shared/secrets.sh"
    secret() { printf "%s" "a b c"; }
    result=$(with_secret FOO=mykey -- printenv FOO)
    [ "$result" = "a b c" ]
  '
else
  echo "   SKIP: shared/secrets.sh absent"
fi
echo

echo "7. Keybase removal"
if [ -f "$DOTFILES_ROOT/shared/functions.sh" ]; then
  if bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && ! declare -f _secret_kvstore > /dev/null"; then
    pass "no _secret_kvstore function"
  else
    fail "no _secret_kvstore function"
  fi
  if bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && ! declare -f _secret_kbfs > /dev/null"; then
    pass "no _secret_kbfs function"
  else
    fail "no _secret_kbfs function"
  fi
  if bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && ! declare -f secret_set > /dev/null"; then
    pass "no secret_set function"
  else
    fail "no secret_set function"
  fi
  if bash -c "source \"\$DOTFILES_ROOT/shared/functions.sh\" && ! declare -f secret_del > /dev/null"; then
    pass "no secret_del function"
  else
    fail "no secret_del function"
  fi
else
  echo "   SKIP: shared/functions.sh absent"
fi
echo

echo "8. secrets_decrypt atomicity"
# Run against a COPY in a temp dir: this used to write over the operator's real
# decrypted store and restore it only on the success path, so an interrupt left
# 'test-content' in place with the .bak as the only recovery.
check "secrets_decrypt does not clobber plaintext when _sops_decrypt fails" bash -c '
  _tmp="$(mktemp -d)"
  trap "rm -rf \"$_tmp\"" EXIT
  mkdir -p "$_tmp/secrets"
  source "$DOTFILES_ROOT/shared/secrets.sh"
  _SECRETS_PLAIN_FILE="$_tmp/secrets/secrets.yaml"
  printf "test-content" > "$_SECRETS_PLAIN_FILE"
  _sops_decrypt() { return 1; }
  secrets_decrypt >/dev/null 2>&1 || true
  [ "$(cat "$_SECRETS_PLAIN_FILE")" = "test-content" ]
'
echo

echo "9. secrets_encrypt locking"
_LOCKDIR_BACKUP=""
if [ -d "${XDG_RUNTIME_DIR:-/tmp}/.dotfiles-secrets-encrypt.lockdir" ]; then
  _LOCKDIR_BACKUP="${XDG_RUNTIME_DIR:-/tmp}/.dotfiles-secrets-encrypt.lockdir.bak"
  mv "${XDG_RUNTIME_DIR:-/tmp}/.dotfiles-secrets-encrypt.lockdir" "$_LOCKDIR_BACKUP"
fi
# The old assertion only checked that a $$-named path did not exist, so it
# passed even if none of the locking code ran. Assert the actual contract: the
# fixed lockdir is HELD while sops runs and RELEASED afterwards.
check "the encrypt lock is held during sops and released after" bash -c '
  source "$DOTFILES_ROOT/shared/secrets.sh"
  _plain="$(mktemp)"; _enc="$(mktemp)"; _marker="$(mktemp)"
  _SECRETS_PLAIN_FILE="$_plain"; _SECRETS_ENC_FILE="$_enc"
  _lockdir="${XDG_RUNTIME_DIR:-/tmp}/.dotfiles-secrets-encrypt.lockdir"
  sops() { [ -d "$_lockdir" ] && printf held > "$_marker"; return 0; }
  _sops_encrypt >/dev/null 2>&1
  _rc=$?
  [ "$_rc" -eq 0 ] || exit 1
  [ "$(cat "$_marker")" = held ] || exit 2
  [ ! -d "$_lockdir" ] || exit 3
'
# _sops_encrypt installs an EXIT trap for its lock and used to clear it with
# `trap - EXIT`, deleting whatever trap the interactive shell already had.
check "a pre-existing EXIT trap survives _sops_encrypt" bash -c '
  source "$DOTFILES_ROOT/shared/secrets.sh"
  sops() { return 0; }
  _tmp="$(mktemp -d "${TMPDIR:-/tmp}/trap-test.XXXXXX")"
  _SECRETS_PLAIN_FILE="$_tmp/plain"
  : > "$_SECRETS_PLAIN_FILE"
  _SECRETS_ENC_FILE="$_tmp/enc"
  trap "echo preserved" EXIT
  _sops_encrypt >/dev/null 2>&1
  _rc=$?
  rm -rf "$_tmp"
  [ "$_rc" -eq 0 ] || exit 2
  case "$(trap -p EXIT)" in
    *preserved*) exit 0 ;;
    *) exit 1 ;;
  esac
'
check "the decrypted cache is dropped when the store changes" bash -c '
  source "$DOTFILES_ROOT/shared/secrets.sh"
  _enc="$(mktemp)"
  _SECRETS_ENC_FILE="$_enc"
  printf "one" > "$_enc"
  _sops_decrypt() { printf "v1"; }
  [ "$(_secrets_cache_get)" = "v1" ] || exit 1
  sleep 1
  printf "two" > "$_enc"
  _sops_decrypt() { printf "v2"; }
  [ "$(_secrets_cache_get)" = "v2" ] || exit 2
  rm -f "$_enc"
'
check "with_secret with no command after -- reports usage under set -u" bash -c '
  set -u
  source "$DOTFILES_ROOT/shared/secrets.sh"
  out=$(with_secret FOO=bar -- 2>&1)
  rc=$?
  [ "$rc" -eq 1 ] || exit 1
  case "$out" in *Usage*) exit 0 ;; *) exit 2 ;; esac
'
if [ -n "$_LOCKDIR_BACKUP" ]; then
  mv -f "$_LOCKDIR_BACKUP" "${XDG_RUNTIME_DIR:-/tmp}/.dotfiles-secrets-encrypt.lockdir"
fi
rm -f "${XDG_RUNTIME_DIR:-/tmp}/.dotfiles-secrets-encrypt.lockdir" 2> /dev/null || true
echo

echo "10. Ephemeral dual-recipient round-trip (CI-safe)"
# Validates the sops/age toolchain itself — including the two-recipient
# topology .sops.yaml now uses — with throwaway keys, never touching the
# real store or the machine's age identity. sops resolves creation rules
# from the plaintext's directory tree, so the ephemeral store gets its own
# .sops.yaml and encryption runs from inside the temp dir (otherwise the
# repo's unanchored secrets/ rule would hijack the temp path).
if command -v sops > /dev/null 2>&1 && command -v age-keygen > /dev/null 2>&1; then
  SOPS_BIN="$(mise which sops 2> /dev/null)"
  [ -n "$SOPS_BIN" ] || SOPS_BIN="$(command -v sops)"
  RT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-roundtrip.XXXXXX")"
  mkdir -p "$RT_DIR/store"
  age-keygen -o "$RT_DIR/k1.txt" > /dev/null 2>&1
  age-keygen -o "$RT_DIR/k2.txt" > /dev/null 2>&1
  K1_PUB="$(age-keygen -y "$RT_DIR/k1.txt" 2> /dev/null)"
  K2_PUB="$(age-keygen -y "$RT_DIR/k2.txt" 2> /dev/null)"
  printf 'creation_rules:\n  - path_regex: store/[^.]*\\.yaml$\n    age: %s,%s\n' "$K1_PUB" "$K2_PUB" > "$RT_DIR/.sops.yaml"
  printf 'roundtrip:\n  probe: ephemeral-secret-value-12345\n' > "$RT_DIR/store/plain.yaml"
  _rt_prev="$PWD"
  _rt_enc=0
  if cd "$RT_DIR" && SOPS_AGE_KEY_FILE="$RT_DIR/k1.txt" "$SOPS_BIN" encrypt --output store/enc.yaml store/plain.yaml 2> /dev/null; then
    _rt_enc=1
  fi
  cd "$_rt_prev" || true
  if [ "$_rt_enc" = "1" ]; then
    check "ephemeral store encrypts to two recipients" test -s "$RT_DIR/store/enc.yaml"
    if SOPS_AGE_KEY_FILE="$RT_DIR/k1.txt" "$SOPS_BIN" -d "$RT_DIR/store/enc.yaml" 2> /dev/null | grep -q "ephemeral-secret-value-12345"; then
      pass "recipient 1 decrypts the round-trip"
    else
      fail "recipient 1 decrypts the round-trip"
    fi
    if SOPS_AGE_KEY_FILE="$RT_DIR/k2.txt" "$SOPS_BIN" -d "$RT_DIR/store/enc.yaml" 2> /dev/null | grep -q "ephemeral-secret-value-12345"; then
      pass "recipient 2 decrypts the round-trip"
    else
      fail "recipient 2 decrypts the round-trip"
    fi
  else
    fail "ephemeral two-recipient encryption"
  fi
  rm -rf "$RT_DIR"
else
  echo "   SKIP: sops or age-keygen missing"
fi
echo

TOTAL=$((PASSED + FAILED))
echo "────────────────────────────────"
echo "Total: $TOTAL  Passed: $PASSED  Failed: $FAILED"
[[ $FAILED -eq 0 ]] && echo "✅ All secret tests passed!" && exit 0 || {
  echo "WARN: $FAILED test(s) failed."
  exit 1
}
