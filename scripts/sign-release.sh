#!/bin/sh
# Re-sign a built wooloo.app with wooloo's release certificate, in place, from the innermost code
# outwards. macOS ties the access a user grants (protected folders, Keychain items, notifications)
# to the app's designated requirement. Ad hoc, that is the exact binary's hash and changes with
# every release; signed with this certificate it is "this identifier, signed by this
# certificate", and stays the same from one release to the next. It is not a Developer ID: the
# app is still not notarized and Gatekeeper still blocks its first launch.
#
#   scripts/sign-release.sh <wooloo.app>
#
# The identity comes from WOOLOO_SIGNING_P12 (the .p12, base64) and WOOLOO_SIGNING_PASSWORD (CI),
# or from WOOLOO_SIGNING_P12_FILE and WOOLOO_SIGNING_PASSWORD_FILE (a local try). It must be the
# certificate committed as scripts/release-signing-certificate.pem: a different one would change
# every user's code identity. scripts/create-signing-certificate.sh creates both.
set -eu

if [ $# -ne 1 ] || [ ! -d "$1/Contents/MacOS" ]; then
    echo "usage: $0 <wooloo.app>" >&2
    exit 2
fi
task_app=$(CDPATH= cd -- "$1" && pwd)
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_pinned="$task_root/scripts/release-signing-certificate.pem"
task_openssl=/usr/bin/openssl
# The bundled Herdr is a bare executable whose ad hoc identifier embeds its hash; a fixed
# identifier keeps the launchd server's own code identity stable across Herdr versions too.
task_helper_identifier=dev.wooloo.herdr

if [ ! -f "$task_pinned" ]; then
    echo "error: $task_pinned is missing; create the certificate with scripts/create-signing-certificate.sh" >&2
    exit 1
fi

task_work=$(mktemp -d)
task_keychain="$task_work/signing.keychain-db"
task_searchlist="$task_work/searchlist"
# codesign finds an identity only through the user's keychain search list; restore it on exit.
task_restore_searchlist() {
    [ -f "$task_searchlist" ] || return 0
    set --
    while IFS= read -r task_entry; do set -- "$@" "$task_entry"; done < "$task_searchlist"
    security list-keychains -d user -s "$@"
}
task_cleanup() {
    task_restore_searchlist || true
    security delete-keychain "$task_keychain" 2>/dev/null || true
    rm -rf "$task_work"
}
trap task_cleanup EXIT HUP INT TERM

umask 077
if [ -n "${WOOLOO_SIGNING_P12:-}" ]; then
    printf '%s' "$WOOLOO_SIGNING_P12" | base64 -D -o "$task_work/identity.p12"
elif [ -n "${WOOLOO_SIGNING_P12_FILE:-}" ]; then
    cp "$WOOLOO_SIGNING_P12_FILE" "$task_work/identity.p12"
else
    echo "error: set WOOLOO_SIGNING_P12 (base64) or WOOLOO_SIGNING_P12_FILE" >&2
    exit 1
fi
if [ -n "${WOOLOO_SIGNING_PASSWORD:-}" ]; then
    task_password=$WOOLOO_SIGNING_PASSWORD
elif [ -n "${WOOLOO_SIGNING_PASSWORD_FILE:-}" ]; then
    task_password=$(cat "$WOOLOO_SIGNING_PASSWORD_FILE")
else
    echo "error: set WOOLOO_SIGNING_PASSWORD or WOOLOO_SIGNING_PASSWORD_FILE" >&2
    exit 1
fi

task_fingerprint() { "$task_openssl" x509 -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr 'a-f' 'A-F'; }
task_expected=$(task_fingerprint < "$task_pinned")
task_actual=$(printf '%s' "$task_password" | "$task_openssl" pkcs12 -in "$task_work/identity.p12" -nokeys \
    -clcerts -passin stdin 2>/dev/null | task_fingerprint)
if [ "$task_actual" != "$task_expected" ]; then
    echo "error: the signing identity ($task_actual) is not the pinned certificate ($task_expected)" >&2
    exit 1
fi

# A throwaway keychain, so the key never lands in the login keychain and nothing prompts.
task_keychain_password=$("$task_openssl" rand -hex 24)
security create-keychain -p "$task_keychain_password" "$task_keychain"
security set-keychain-settings -lut 3600 "$task_keychain"
security unlock-keychain -p "$task_keychain_password" "$task_keychain"
security import "$task_work/identity.p12" -k "$task_keychain" -P "$task_password" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$task_keychain_password" "$task_keychain" >/dev/null
rm -f "$task_work/identity.p12"
security list-keychains -d user | sed 's/^[[:space:]]*"//; s/"[[:space:]]*$//' > "$task_work/searchlist.new"
mv "$task_work/searchlist.new" "$task_searchlist"
set --
while IFS= read -r task_entry; do set -- "$@" "$task_entry"; done < "$task_searchlist"
security list-keychains -d user -s "$task_keychain" "$@"

task_sign() {
    codesign --force --sign "$task_expected" --keychain "$task_keychain" --timestamp=none "$@"
}

# Everything that carries code: nested bundles, and Mach-O files that are not a bundle's main
# executable (a bundle signs that one itself). Deepest first, so each container seals signed code.
task_is_macho() { file -b "$1" | grep -q 'Mach-O'; }
task_list="$task_work/code"
: > "$task_list"
find "$task_app/Contents" -type d \( -name '*.app' -o -name '*.xpc' -o -name '*.framework' \
    -o -name '*.appex' -o -name '*.plugin' \) -print >> "$task_list"
find "$task_app/Contents" -type f -perm -u+x -print | while IFS= read -r task_file; do
    task_parent=$(basename "$(dirname "$task_file")")
    task_grandparent=$(basename "$(dirname "$(dirname "$task_file")")")
    # Contents/MacOS/<main>, or a framework's Versions/<X>/<name>.
    if [ "$task_parent" = MacOS ]; then continue; fi
    if [ "$task_grandparent" = Versions ] && [ -d "$(dirname "$task_file")/Resources" ] \
        && [ "$(basename "$task_file")" = "$(basename "$(dirname "$(dirname "$(dirname "$task_file")")")" .framework)" ]; then
        continue
    fi
    if task_is_macho "$task_file"; then printf '%s\n' "$task_file"; fi
done >> "$task_list"
# A symlinked path (Sparkle.framework/Updater.app → Versions/Current/…) names code signed through
# its real path; keep the real paths only.
task_sorted="$task_work/sorted"
while IFS= read -r task_item; do
    task_real=$(cd "$(dirname "$task_item")" && pwd -P)/$(basename "$task_item")
    if [ -L "$task_item" ]; then continue; fi
    case "$task_real" in *"/Versions/Current/"*) continue ;; esac
    printf '%s\t%s\n' "$(printf '%s' "$task_real" | tr -cd '/' | wc -c | tr -d ' ')" "$task_real"
done < "$task_list" | sort -t "$(printf '\t')" -k1,1nr -k2,2 | cut -f2 | uniq > "$task_sorted"

while IFS= read -r task_item; do
    if [ "$task_item" = "$task_app/Contents/Helpers/herdr" ]; then
        task_sign --identifier "$task_helper_identifier" --preserve-metadata=entitlements,flags,runtime "$task_item"
    elif [ "$task_item" = "$task_app/Contents/Helpers/herdr-crew-up" ]; then
        task_sign --identifier dev.wooloo.herdr-crew-up --preserve-metadata=entitlements,flags,runtime "$task_item"
    elif [ "$task_item" = "$task_app/Contents/Helpers/herdr-crew" ]; then
        task_sign --identifier dev.wooloo.herdr-crew --preserve-metadata=entitlements,flags,runtime "$task_item"
    elif [ "$task_item" = "$task_app/Contents/Helpers/wooloo-crew" ]; then
        task_sign --identifier dev.wooloo.crew --preserve-metadata=entitlements,flags,runtime "$task_item"
    else
        task_sign --preserve-metadata=identifier,entitlements,flags,runtime "$task_item"
    fi
    echo "signed ${task_item#"$task_app/"}"
done < "$task_sorted"
task_sign --preserve-metadata=identifier,entitlements,flags,runtime "$task_app"
echo "signed wooloo.app"

# Check the result: valid as a whole, and every piece of code requires this certificate, so no
# ad hoc signature is left behind to change from release to release. A self-signed certificate is
# its own root, so codesign writes the requirement as `certificate root = H"<SHA-1>"`.
codesign --verify --deep --strict "$task_app"
task_requirement="certificate root = H\"$(printf '%s' "$task_expected" | tr 'A-F' 'a-f')\""
{ cat "$task_sorted"; echo "$task_app"; } | while IFS= read -r task_item; do
    task_designated=$(codesign -d -r- "$task_item" 2>&1 | sed -n 's/^designated => //p')
    case "$task_designated" in
        *"$task_requirement"*) ;;
        *) echo "error: ${task_item#"$task_app/"} has designated requirement: $task_designated" >&2; exit 1 ;;
    esac
done
task_identifier=$(codesign -dv "$task_app" 2>&1 | sed -n 's/^Identifier=//p')
echo "Signed $task_app ($task_identifier) with certificate $task_expected"
