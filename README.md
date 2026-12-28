# OPcamera

OPcamera is the rebranded continuation of the IGCam iOS camera project. It is a native Swift/SwiftUI application built with AVFoundation, Core Image, Metal, Vision and the vendored StylePortCore implementation.

## Source and migration

- Source repository: https://github.com/mindgrind48-hash/igcam (read-only during this migration)
- Pinned source commit: `ae2972b7b0a952d6decfe1f54163963de379e121`
- Application source baseline: `fb68c99d322addaa4d3511eb7f90afd207aa1d3c`
- Destination repository: https://github.com/mindgrind48-hash/opcamera
- Migration record: [Documentation/MIGRATION/OPCAMERA_MIGRATION.md](Documentation/MIGRATION/OPCAMERA_MIGRATION.md)
- Original upstream README preserved at [Documentation/MIGRATION/UPSTREAM_IGCAM_README.md](Documentation/MIGRATION/UPSTREAM_IGCAM_README.md)

The pinned source commit is the newest relevant source head inspected. Its only application-independent change relative to the Round 7 commit is the GitHub Actions runner selection. This repository preserves all tracked source, tests, assets, research, licences and vendored binary resources from that tree.

## Build

Requirements: Xcode 26 or newer with an iOS 26 SDK, and XcodeGen.

```sh
xcodegen generate --spec project.yml
xcodebuild test -project OPcamera.xcodeproj -scheme OPcamera \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max'
xcodebuild build -project OPcamera.xcodeproj -scheme OPcamera \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=''
```

GitHub Actions is defined in [.github/workflows/ios-build.yml](.github/workflows/ios-build.yml). CI also runs migration verification, Metal compilation, simulator tests, a device-target Release build and unsigned IPA packaging where the hosted Xcode runner permits it. An unsigned IPA is not installable until signed with the user's Apple signing credentials.

## Identity and compatibility

- App display name: **OPcamera**
- Bundle identifier: `com.mindgrind.opcamera`
- Test bundle identifier: `com.mindgrind.opcamera.tests`
- The legacy `.igcam` preset extension and its Uniform Type Identifiers are retained intentionally so existing preset files remain interoperable.
- Internal Swift module/type names and IGCam subsystem names remain where they are implementation identifiers.
- The existing app icon is retained; no replacement artwork was fabricated.

## Feature documentation

For the required physical checks, use the [iPhone 17 Pro Max Test Checklist](Documentation/MIGRATION/IPHONE_17_PRO_MAX_TEST_CHECKLIST.md).

See [Feature Inventory](Documentation/ARCHITECTURE/FEATURE_INVENTORY.md), [Architecture](Documentation/ARCHITECTURE/ARCHITECTURE.md), [Apple Hardware Compatibility](RESEARCH/APPLE_HARDWARE_COMPATIBILITY.md), and [Testing Notes](Documentation/TESTING/IMAGE_QUALITY_REPORT.md). Documented or visible features are not proof of physical-device validation; check CI results and the manual test checklist before release.

## Third-party notices

StylePortCore and its resources remain in `Vendor/StylePortCore`. Preserve [Vendor/StylePortCore/LICENSE](Vendor/StylePortCore/LICENSE) and [NOTICE.md](NOTICE.md) when distributing.

## iOS App Identifier

- Bundle identifier: `com.mindgrind.igcam`
