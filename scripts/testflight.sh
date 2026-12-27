#!/bin/bash
# Archive and upload are separate so the signed IPA can be checked before delivery.
set -euo pipefail
cd "$(dirname "$0")/.."
bundle=com.tx5dr.ios
out="${TX5DR_RELEASE_DIR:-$PWD/build/testflight}"
ipa="$out/export/TX5DR.ipa"

case "${1:-}" in
  archive)
    : "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to the App Store distribution team}"
    profile="${PROVISIONING_PROFILE_SPECIFIER:-TX5DR App Store}"
    if [[ -e "$out" ]]; then
      echo "Choose a new TX5DR_RELEASE_DIR to preserve the existing archive." >&2
      exit 1
    fi
    mkdir -p "$out"
    options="$out/ExportOptions.plist"
    plutil -create xml1 "$options"
    plutil -insert method -string app-store-connect "$options"
    plutil -insert destination -string export "$options"
    plutil -insert signingStyle -string manual "$options"
    plutil -insert teamID -string "$DEVELOPMENT_TEAM" "$options"
    plutil -insert signingCertificate -string "Apple Distribution" "$options"
    plutil -insert provisioningProfiles -dictionary "$options"
    plutil -insert 'provisioningProfiles.com\.tx5dr\.ios' -string "$profile" "$options"
    plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"
    plutil -insert uploadSymbols -bool YES "$options"

    xcodebuild -quiet -project TX5DR.xcodeproj -scheme TX5DR -configuration Release \
      -destination 'generic/platform=iOS' -archivePath "$out/TX5DR.xcarchive" \
      CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
      CODE_SIGN_IDENTITY="Apple Distribution" PROVISIONING_PROFILE_SPECIFIER="$profile" archive
    xcodebuild -exportArchive -archivePath "$out/TX5DR.xcarchive" \
      -exportOptionsPlist "$options" -exportPath "$out/export"
    ditto -x -k "$ipa" "$out/check"
    app="$out/check/Payload/TX5DR.app"
    codesign --verify --deep --strict "$app"
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" == "$bundle" ]]
    security cms -D -i "$app/embedded.mobileprovision" > "$out/profile.plist"
    [[ "$(plutil -extract Entitlements.application-identifier raw "$out/profile.plist")" == "$DEVELOPMENT_TEAM.$bundle" ]]
    [[ "$(plutil -extract Entitlements.get-task-allow raw "$out/profile.plist")" == false ]]
    [[ "$(plutil -extract Entitlements.beta-reports-active raw "$out/profile.plist")" == true ]]
    for field in CFBundleVersion CFBundleShortVersionString; do
      value=$(plutil -extract "$field" raw "$app/Info.plist")
      [[ "$value" == "$(plutil -extract "ApplicationProperties.$field" raw "$out/TX5DR.xcarchive/Info.plist")" ]]
      echo "$field $value"
    done
    shasum -a 256 "$ipa" > "$out/ipa.sha256"
    cat "$out/ipa.sha256"
    ;;
  validate|upload)
    [[ "$(shasum -a 256 "$ipa")" == "$(cat "$out/ipa.sha256")" ]] || {
      echo "IPA does not match the archived build." >&2
      exit 1
    }
    : "${ASC_KEY_PATH:?Set ASC_KEY_PATH to your App Store Connect .p8 file}"
    name="$(basename "$ASC_KEY_PATH" .p8)"
    key="${ASC_KEY_ID:-${name#*_}}"
    auth=(--api-key "$key" --p8-file-path "$ASC_KEY_PATH")
    if [[ -n "${ASC_ISSUER_ID:-}" ]]; then
      auth+=(--api-issuer "$ASC_ISSUER_ID")
    else
      # Individual keys have no issuer. altool still requires the argument.
      auth+=(--api-issuer "$key" --api-key-subject user)
    fi
    if [[ "$1" == validate ]]; then
      xcrun altool --validate-app -f "$ipa" -t ios "${auth[@]}"
    else
      xcrun altool --upload-package "$ipa" "${auth[@]}" --wait
    fi
    ;;
  *) echo "Usage: $0 archive|validate|upload" >&2; exit 2 ;;
esac
