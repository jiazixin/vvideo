#!/bin/sh
# Build and verify an unsigned Release .ipa for personal re-signing
# (Sideloadly, AltStore, SideStore, etc.). Locates the repository root
# relative to this script so it can be run from any directory.
set -eu

usage() {
  cat <<'EOF' >&2
Usage: package-ios-unsigned-ipa.sh --version <ver> --build-number <int> --output <path> [--derived-data <path>]
EOF
  exit 2
}

version=""
build_number=""
output=""
derived_data=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version)
      [ "$#" -ge 2 ] || usage
      version=$2
      shift 2
      ;;
    --build-number)
      [ "$#" -ge 2 ] || usage
      build_number=$2
      shift 2
      ;;
    --output)
      [ "$#" -ge 2 ] || usage
      output=$2
      shift 2
      ;;
    --derived-data)
      [ "$#" -ge 2 ] || usage
      derived_data=$2
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    *)
      printf 'unknown argument: %s\n' "$1" >&2
      usage
      ;;
  esac
done

[ -n "$version" ] || { echo "--version is required" >&2; exit 2; }
[ -n "$output" ] || { echo "--output is required" >&2; exit 2; }
case "$build_number" in
  ''|0*|*[!0-9]*)
    echo "--build-number must be a positive integer without leading zeros" >&2
    exit 2
    ;;
esac

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)
if [ -z "$derived_data" ]; then
  derived_data="$repo_root/ios/build/DerivedData"
fi

output_dir=$(dirname -- "$output")
mkdir -p "$output_dir"
output_abs="$(CDPATH= cd -- "$output_dir" && pwd)/$(basename -- "$output")"

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/vvideo-ios-ipa.XXXXXX")
trap 'rm -rf "$tmp_dir"' EXIT

archive_path="$tmp_dir/vvideo.xcarchive"
bundle_id="dev.vvideo.personal"

xcodebuild archive \
  -project "$repo_root/ios/vvideo.xcodeproj" \
  -scheme vvideo \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive_path" \
  -derivedDataPath "$derived_data" \
  -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" \
  MARKETING_VERSION="$version" \
  CURRENT_PROJECT_VERSION="$build_number"

built_app="$archive_path/Products/Applications/vvideo.app"
[ -d "$built_app" ] || { echo "expected app bundle missing: $built_app" >&2; exit 1; }

payload_dir="$tmp_dir/Payload"
app_dir="$payload_dir/vvideo.app"
mkdir -p "$payload_dir"
ditto "$built_app" "$app_dir"

# Verify bundle metadata, architecture, embedded frameworks, and unsigned state.
info_plist="$app_dir/Info.plist"
[ -f "$info_plist" ] || { echo "Info.plist missing in app bundle" >&2; exit 1; }

got_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$info_plist")
got_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$info_plist")
got_bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$info_plist")

[ "$got_version" = "$version" ] || {
  printf 'CFBundleShortVersionString mismatch: got %s, want %s\n' "$got_version" "$version" >&2
  exit 1
}
[ "$got_build" = "$build_number" ] || {
  printf 'CFBundleVersion mismatch: got %s, want %s\n' "$got_build" "$build_number" >&2
  exit 1
}
[ "$got_bundle_id" = "$bundle_id" ] || {
  printf 'CFBundleIdentifier mismatch: got %s, want %s\n' "$got_bundle_id" "$bundle_id" >&2
  exit 1
}

archs=$(lipo -archs "$app_dir/vvideo")
case " $archs " in
  *" arm64 "*) ;;
  *) printf 'expected arm64 binary, got: %s\n' "$archs" >&2; exit 1 ;;
esac
case " $archs " in
  *" x86_64 "*) printf 'unexpected simulator slice in binary: %s\n' "$archs" >&2; exit 1 ;;
esac

[ ! -e "$app_dir/_CodeSignature" ] || { echo "unsigned IPA must not contain _CodeSignature" >&2; exit 1; }
[ ! -e "$app_dir/embedded.mobileprovision" ] || { echo "unsigned IPA must not contain embedded.mobileprovision" >&2; exit 1; }
if codesign --verify "$app_dir" >/dev/null 2>&1; then
  echo "unsigned IPA unexpectedly passed codesign verification" >&2
  exit 1
fi

[ -d "$app_dir/Frameworks/Libmpv.framework" ] || { echo "Libmpv.framework missing from app bundle" >&2; exit 1; }
[ -f "$app_dir/PrivacyInfo.xcprivacy" ] || { echo "PrivacyInfo.xcprivacy missing from app bundle" >&2; exit 1; }

leaked=$(find "$app_dir" -maxdepth 3 \( -name '*.xcconfig' -o -name '*.entitlements' \))
if [ -n "$leaked" ]; then
  printf 'unexpected build config files copied into app bundle:\n%s\n' "$leaked" >&2
  exit 1
fi

rm -f "$output_abs"
(cd "$tmp_dir" && zip -r -y -q "$output_abs" Payload)

entries=$(unzip -Z1 "$output_abs")
printf '%s\n' "$entries" | grep -qx 'Payload/vvideo.app/Info.plist' || {
  echo "IPA archive missing Payload/vvideo.app/Info.plist" >&2
  exit 1
}
printf '%s\n' "$entries" | grep -qx 'Payload/vvideo.app/vvideo' || {
  echo "IPA archive missing Payload/vvideo.app/vvideo" >&2
  exit 1
}

printf 'Packaged unsigned IPA: %s (version=%s build=%s archs=%s)\n' \
  "$output_abs" "$got_version" "$got_build" "$archs"
