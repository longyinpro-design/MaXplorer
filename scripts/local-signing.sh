#!/bin/bash
# Local, self-signed code signing identity for MaXplorer.
#
# Why this exists: macOS ties "Files and Folders" / removable-volume access
# (TCC) to an app's signing identity. An ad-hoc signature is derived from the
# binary's own cdhash, so every rebuild looks like a brand-new app to macOS and
# the permission prompt comes back. Signing every local build with one stable
# self-signed certificate gives the app a designated requirement that survives
# rebuilds, so a permission granted once is kept.
#
# The identity lives in its own keychain so the login keychain is never
# touched and codesign never asks for a password.
#
# Usage:
#   scripts/local-signing.sh create          One-time setup (idempotent).
#   scripts/local-signing.sh sign <bundle>   Sign a bundle when the identity exists.
#   scripts/local-signing.sh status [<bundle>]
#
# Environment:
#   MAXPLORER_SIGN_IDENTITY   Use a different identity (e.g. "Apple Development:
#                             Your Name (TEAMID)"). Defaults to the local one.
#   MAXPLORER_SIGNING_DIR     Where the local keychain and its password live.
set -euo pipefail

local_identity="MaXplorer Local Signing"
support_dir="${MAXPLORER_SIGNING_DIR:-$HOME/Library/Application Support/MaXplorer/local-signing}"
keychain="$support_dir/MaXplorer-LocalSigning.keychain"
password_file="$support_dir/keychain-password"
identity="${MAXPLORER_SIGN_IDENTITY:-$local_identity}"

uses_local_identity=false
if [[ "$identity" == "$local_identity" ]]; then
    uses_local_identity=true
fi

keychain_password() {
    if [[ ! -f "$password_file" ]]; then
        echo "No signing keychain password at $password_file" >&2
        return 1
    fi
    cat "$password_file"
}

identity_exists() {
    if [[ "$uses_local_identity" == true ]]; then
        [[ -f "$keychain" ]] || return 1
        security find-identity "$keychain" 2>/dev/null | grep -qF "\"$identity\""
    else
        security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$identity\""
    fi
}

unlock_local_keychain() {
    [[ "$uses_local_identity" == true ]] || return 0
    security unlock-keychain -p "$(keychain_password)" "$keychain" >/dev/null
}

create_identity() {
    if identity_exists; then
        echo "Code signing identity already set up: $identity"
        return 0
    fi

    mkdir -p "$support_dir"
    chmod 700 "$support_dir"
    if [[ ! -f "$password_file" ]]; then
        openssl rand -hex 24 > "$password_file"
        chmod 600 "$password_file"
    fi
    local password
    password="$(keychain_password)"

    if [[ ! -f "$keychain" ]]; then
        security create-keychain -p "$password" "$keychain"
        security set-keychain-settings "$keychain"
    fi
    security unlock-keychain -p "$password" "$keychain" >/dev/null

    local workspace
    workspace="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '$workspace'" EXIT

    # A self-signed certificate with the codeSigning extended key usage is
    # enough for codesign; it does not have to chain to a trusted root.
    openssl req -x509 -newkey rsa:2048 -keyout "$workspace/key.pem" -out "$workspace/cert.pem" \
        -days 3650 -nodes -subj "/CN=$local_identity" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" \
        -addext "basicConstraints=critical,CA:false" >/dev/null 2>&1

    # macOS cannot read the modern PKCS#12 defaults; -legacy is required with
    # OpenSSL 3 and unknown to LibreSSL, so try both forms.
    local pulled=false
    for flavour in -legacy ""; do
        # shellcheck disable=SC2086
        if openssl pkcs12 -export $flavour -inkey "$workspace/key.pem" -in "$workspace/cert.pem" \
            -out "$workspace/identity.p12" -passout "pass:$password" \
            -name "$local_identity" >/dev/null 2>&1; then
            pulled=true
            break
        fi
    done
    if [[ "$pulled" != true ]]; then
        echo "Could not export the signing certificate." >&2
        return 1
    fi

    security import "$workspace/identity.p12" -k "$keychain" -P "$password" \
        -T /usr/bin/codesign -T /usr/bin/security >/dev/null
    # Without a partition list newer macOS refuses to use the key from a
    # non-interactive process ("errSecInternalComponent").
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" \
        "$keychain" >/dev/null 2>&1

    if ! identity_exists; then
        echo "The identity was imported but codesign cannot see it." >&2
        return 1
    fi
    echo "Created code signing identity: $identity"
    echo "Keychain: $keychain"
    echo "macOS reports this certificate as self-signed (not trusted); that is expected"
    echo "and does not stop codesign from using it."
}

sign_bundle() {
    local bundle="${1:?Usage: $0 sign <bundle>}"
    if ! identity_exists; then
        if [[ "$uses_local_identity" == true ]]; then
            echo "No local signing identity yet; keeping the ad-hoc signature."
            echo "Run scripts/local-signing.sh create once to get stable permissions."
        else
            echo "Identity '$identity' not found; keeping the ad-hoc signature." >&2
            return 1
        fi
        return 0
    fi

    unlock_local_keychain
    local arguments=(--force --deep --sign "$identity" --timestamp=none "$bundle")
    if [[ "$uses_local_identity" == true ]]; then
        arguments+=(--keychain "$keychain")
    fi
    /usr/bin/codesign "${arguments[@]}"
    /usr/bin/codesign -dv --verbose=2 "$bundle" 2>&1 | grep -E "^(Identifier|Authority|TeamIdentifier|CandidateCDHash|CDHash)" || true
}

show_status() {
    local bundle="${1:-}"
    if identity_exists; then
        echo "Identity: $identity"
        if [[ "$uses_local_identity" == true ]]; then
            echo "Keychain: $keychain"
        fi
    else
        echo "Identity: $identity (not set up)"
    fi
    if [[ -n "$bundle" ]]; then
        /usr/bin/codesign -d -r- "$bundle" 2>&1 | tail -2
    fi
}

case "${1:-}" in
    create) create_identity ;;
    sign) shift; sign_bundle "$@" ;;
    status) shift || true; show_status "${1:-}" ;;
    *)
        echo "Usage: $0 {create|sign <bundle>|status [<bundle>]}" >&2
        exit 2
        ;;
esac
