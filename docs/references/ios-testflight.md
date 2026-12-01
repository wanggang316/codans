# iOS TestFlight Setup

External records for the iOS companion app. This page holds identifiers only; keys and certificates stay outside the repository.

| Record | Value |
|---|---|
| Team ID | `HC438T2B8P` |
| Bundle ID | `com.gumpw.codans.mobile` (resource `M8J46YT6L5`) |
| App Store Connect app | `Codans`, Apple ID `6841235878`, SKU `codans-mobile`, primary language `en-US` |
| Internal TestFlight group | `Internal` (`850acb89-f7e0-4e6c-8c31-99edfa1cdc21`), access to all builds |

## Build and upload

The marketing version comes from `apps/mac/Configurations/Project.xcconfig`. The build number is `yyyymmddNNN` and must increase with each upload.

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
