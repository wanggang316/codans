# iOS TestFlight Setup

External records for the iOS companion app. This page holds identifiers only; keys and certificates stay outside the repository.

| Record | Value |
|---|---|
| Team ID | `HC438T2B8P` |
| Bundle ID | `com.gumpw.codans.mobile` (resource `M8J46YT6L5`) |
| App Store Connect app | `Codans`, Apple ID `6841235878`, SKU `codans-mobile`, primary language `en-US` |
| App Store profile for CI | `codans-mobile AppStore` (`6U6D2AW7Z2`), manual, with Apple Distribution certificate `SRH6U6PUU9`; both expire 2027-11-19 |
| GitHub environment | `testflight`, deployment branch `main` only |
| Internal TestFlight group | `Internal` (`850acb89-f7e0-4e6c-8c31-99edfa1cdc21`), access to all builds |

## Build number

The marketing version comes from `apps/mac/Configurations/Project.xcconfig`. The build number is `yyyymmddNNN`, where the date is the Asia/Shanghai calendar day, and it must increase with each upload. `CURRENT_PROJECT_VERSION` in the xcconfig is the Mac app's number; each iOS build gets its number on the command line.

The CI lane reads the latest uploaded number from App Store Connect and takes the first number of the day, or the latest number plus one when that is higher (`apps/ios/fastlane/lib/build_number.rb`). A local build takes its number by hand under the same rule.

## Release from GitHub Actions

The `ios-testflight` workflow (`.github/workflows/ios-testflight.yml`) builds `main` on an Xcode 27 runner and runs the fastlane lane `ios testflight` (`apps/ios/fastlane/Fastfile`). The lane archives the Release configuration, signs it with manual signing, exports the `.ipa`, uploads it, and waits up to 30 minutes for App Store Connect to process the build. The `Internal` group has access to all builds, so a processed build reaches the testers without a further step. The lane does not create certificates, profiles, apps or groups, and it does not submit a build for review.

To release: Actions → **ios-testflight** → **Run workflow** on `main`. Clear **upload** to stop after the signed export; use this to test a change to the signing material.

If a run fails after fastlane reports a successful upload, the build is on App Store Connect. Do not run the workflow again for the same commit; look at the build in TestFlight.

### Secrets

The secrets are in the GitHub environment `testflight`. The environment accepts only the `main` branch, so a workflow on another branch or in a fork cannot read them.

| Secret | Value |
|---|---|
| `ASC_KEY_ID` | ID of the App Store Connect API key for CI |
| `ASC_ISSUER_ID` | Issuer ID of that key |
| `ASC_KEY_P8_BASE64` | The `.p8` file of that key, base64 |
| `IOS_DIST_CERT_P12_BASE64` | The Apple Distribution certificate with its private key (`.p12`), base64 |
| `IOS_DIST_CERT_PASSWORD` | Password of that `.p12` |
| `IOS_APPSTORE_PROFILE_BASE64` | An App Store provisioning profile for `com.gumpw.codans.mobile` that contains that certificate, base64 |

The API key is a team key with a low role: the lane only reads builds and uploads one. The key that manages certificates and profiles is never a CI secret. The profile must be a manual profile; Xcode refuses a profile that Xcode manages (`iOS Team Store Provisioning Profile: …`) under manual signing. The certificate and the profile expire together; replace both secrets then.

## Local build and upload

A local build uses automatic signing with an App Store Connect API key that can manage signing.

```bash
make ios-generate
cd apps/ios
xcodebuild -workspace CodansMobile.xcworkspace -scheme CodansMobile -configuration Release \
  -destination 'generic/platform=iOS' -skipPackagePluginValidation \
  -archivePath <out>/Codans.xcarchive -allowProvisioningUpdates \
  -authenticationKeyPath <key.p8> -authenticationKeyID <key id> -authenticationKeyIssuerID <issuer id> \
  DEVELOPMENT_TEAM=HC438T2B8P CURRENT_PROJECT_VERSION=<build number> archive
xcodebuild -exportArchive -archivePath <out>/Codans.xcarchive -exportPath <out>/export \
  -exportOptionsPlist <export.plist> -allowProvisioningUpdates \
  -authenticationKeyPath <key.p8> -authenticationKeyID <key id> -authenticationKeyIssuerID <issuer id>
xcrun altool --upload-app -f <out>/export/Codans.ipa -t ios \
  --apiKey <key id> --apiIssuer <issuer id> --p8-file-path <key.p8>
make mac-generate
```

The export options use method `app-store-connect`, automatic signing, and `manageAppVersionAndBuildNumber` set to `false`. Run `make mac-generate` afterwards: `make ios-generate` leaves the Mac workspace unusable.
