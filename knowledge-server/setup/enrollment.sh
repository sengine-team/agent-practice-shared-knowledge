#!/usr/bin/env bash
# The two readers call fail, which must end the run: call them as plain statements, never in a
# condition or a command substitution. Each sets all of its results again for every key.
read_key_role() { # read_key_role NAME AGENT_ADDRESSES APPROVER_ADDRESSES -> sets the caller's role, host and restriction
  local name="$1"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail "bad key file name: $name.pub"
  host="$name"
  restriction="$2"
  case "$name" in
    owner | owner-*) role=owner ;;
    approver-*)
      role=approver
      host="${name#approver-}"
      restriction="$3"
      [ -n "$restriction" ] || fail "approver key $name.pub needs approver_from in server.conf"
      ;;
    *) role=agent ;;
  esac
  [[ "$host" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail "bad host in $name.pub"
}
read_enrolled_key() { # read_enrolled_key FILE NAME -> validates the key; sets the caller's type, blob and fingerprint
  local pub="$1" name="$2"
  blob=
  if ! read -r type blob _ <"$pub" && [ -z "$blob" ]; then
    fail "could not read $name.pub"
  fi
  case "$type" in
    ssh-ed25519 | sk-ssh-ed25519@openssh.com | ecdsa-sha2-nistp256 | sk-ecdsa-sha2-nistp256@openssh.com | ssh-rsa) ;;
    *) fail "$name.pub does not start with a known key type" ;;
  esac
  [[ "$blob" =~ ^[A-Za-z0-9+/]+=*$ ]] || fail "invalid public key in $name.pub"
  fingerprint="$(printf '%s %s\n' "$type" "$blob" | ssh-keygen -l -E sha256 -f - 2>/dev/null)" ||
    fail "invalid public key in $name.pub"
  read -r _ fingerprint _ <<<"$fingerprint"
  [[ "$fingerprint" =~ ^SHA256:[A-Za-z0-9+/]{43}$ ]] || fail "ssh-keygen gave no fingerprint for $name.pub"
}
# Render authorized_keys in the installer's command substitution, which scopes nullglob.
compile_authorized_keys() {
  local directory="$1" repository="$2" agent_addresses="$3" approver_addresses="$4" require_owner_pin="$5"
  local owner_fingerprints="$6" pub name host restriction role type blob options line fingerprint
  command -v ssh-keygen >/dev/null || fail "ssh-keygen is required to validate enrolled public keys"
  shopt -s nullglob
  local -a key_lines=()
  local -A enrolled=()
  for pub in "$directory"/*.pub; do
    name="$(basename "$pub" .pub)" || fail "could not name the public key $pub"
    read_key_role "$name" "$agent_addresses" "$approver_addresses"
    read_enrolled_key "$pub" "$name"
    if [[ "$role" == owner && ",$owner_fingerprints," != *",$fingerprint,"* ]]; then
      fail "$name.pub needs its fingerprint in owner_fingerprints"
    fi
    [ -z "${enrolled[$blob]-}" ] || fail "duplicate public key in $name.pub"
    enrolled[$blob]=1
    options=restrict
    if [ -n "$restriction" ]; then options+=",from=\"$restriction\""; fi
    if [ "$role" = owner ] && [ "$require_owner_pin" = true ]; then
      case "$type" in
        sk-*) options+=,verify-required ;;
        *) fail "owner_requires_pin=true needs a security key (sk-*) in $name.pub" ;;
      esac
    fi
    printf -v line '%s,command="knowledge-shell %s %s %s" %s %s' "$options" "$role" "$host" "$repository" "$type" "$blob"
    key_lines+=("$line")
  done
  [ "${#key_lines[@]}" -gt 0 ] || fail "no *.pub keys found in $directory"
  printf '%s\n' "${key_lines[@]}"
}
