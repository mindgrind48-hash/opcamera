# OPcamera Source Migration and Audit Record

## Pinned source

- Repository: `mindgrind48-hash/igcam` (read-only)
- Selected tree commit: `ae2972b7b0a952d6decfe1f54163963de379e121`
- Application code parent: `fb68c99d322addaa4d3511eb7f90afd207aa1d3c`
- Source pull request: [#7](https://github.com/mindgrind48-hash/igcam/pull/7), open and unmerged at selection time.
- Source Actions run #27: [52122612707](https://github.com/mindgrind48-hash/igcam/actions/runs/52122612707), failed/cancelled at the job level.
- Source Actions run #28: [52124497176](https://github.com/mindgrind48-hash/igcam/actions/runs/52124497176), later completed with a cancelled job.
- The pinned commit only changes the Actions runner selection relative to the Round 7 app commit; it contains the newest relevant application tree.

## Migration integrity

- Source tree: 263 tree entries, 203 tracked files and 120 unique Git blobs.
- All 120 unique source blobs were recreated in the destination with identical Git blob SHA values.
- All 203 source paths were added to the destination; the source files' paths and blob SHAs were subsequently compared against the destination tree.
- Destination-only migration workflow: `.github/workflows/migrate-opcamera.yml`.
- No source submodules or Git LFS pointer files were present in the selected tree.
- Source app, tests, assets, asset catalogs, Metal shader, StylePortCore sources/resources/binary profiles, research, docs, workflows and notices are retained.
- The original upstream README has been preserved separately in this folder.
- Existing `main` history was not rewritten; migration work is isolated on `release/opcamera-full-port-audit`.

## Rebranding

- Xcode app target and scheme: `OPcamera`.
- Unit-test target: `OPcameraTests`.
- App bundle identifier: `com.mindgrind.opcamera`.
- Test bundle identifier: `com.mindgrind.opcamera.tests`.
- Display name: `OPcamera`.
- All XCTest `@testable import igcam` statements are changed to `@testable import OPcamera`.
- Legacy `.igcam` extension and associated UTI identifiers are retained intentionally for preset interoperability.
- Existing app icon retained.

## Confirmed source-code defect and remediation

The source Focus Stack captures standard 12MP images, allows up to 12 focus-bracket frames and rendered every frame to a retained RGBA8 array before fusion. At 4032×3024, one array is 48,771,072 bytes (about 46.5 MiB); 12 such arrays consume about 558 MiB before the fused output, input frames, Core Image/GPU surfaces or Photos processing.

OPcamera adds a checked 128 MiB aggregate source-RGBA budget. The memory planner keeps two full-resolution 12MP frames at native dimensions, scales larger stacks before converting to retained RGBA buffers, checks integer multiplication for overflow, and reports downscaled output dimensions in the save confirmation. A deterministic XCTest covers the two-frame 12MP case, twelve-frame 12MP case, invalid count and invalid dimensions.

This bounds retained source RGBA arrays only. It does not claim to cap the complete application working set; physical-device memory profiling remains mandatory.

## Other reviewed areas

- Camera/microphone permissions are independently requested.
- Camera capabilities and supported capture formats are checked before feature selection.
- RotationCoordinator values are applied separately to preview and capture connections.
- The camera observes system pressure and adapts some processing workloads.
- Focus-bracket autofocus retries and restores autofocus on success, failure and cancellation.
- Video recording uses bounded retry queues and reports success only after writer finalization.
- Local-vault writes use atomic file writes and index commit/rollback handling.
- Video metadata rotation is assigned at recording start in the writer-transform path; dynamic rotation during an active recording needs physical-device validation. Apple documents separate live preview/capture angles and the use of writer-input transforms for AVAssetWriter pipelines.

## Open review items

- **P2 — Video orientation across device rotation:** In the metadata path, OPcamera sets `AVAssetWriterInput.transform` once when recording starts. Apple's API documentation states this value cannot be changed after writing starts; the physical behavior when the device rotates during a clip therefore needs a product decision (orientation lock/notification or a future segmented-recording design) and device verification. The effects/GPU recording path must be evaluated separately.
- **P2 — Vault sidecar/index crash window:** `updateRecipe` writes the recipe sidecar before committing the updated index entry. A process termination between those atomic writes can leave the sidecar newer than the recipe embedded in the index. Existing rollback handles ordinary thrown errors but cannot execute after process termination. The rendered original is versioned and retained; startup reconciliation or a single atomic transaction for the sidecar/index remains future work.

These items are documented risks, not claims that a data-loss event or a user-visible video defect was reproduced. They must be retested/accepted before release.

## Physical-device checklist

See [iPhone 17 Pro Max Test Checklist](IPHONE_17_PRO_MAX_TEST_CHECKLIST.md) for first-launch permissions, lenses, preview/capture framing, RAW/ProRAW, Live Photos, Panorama, Focus Stack, video formats/orientation/audio, vault persistence, storage failure, interruptions and thermal stress.

## Validation status

The destination workflow performs source-tree verification, XcodeGen generation, Metal shader compilation, simulator XCTest, an unsigned arm64 device-target Release build, bundle validation, unsigned IPA packaging and SHA-256 generation when a macOS runner is available.

An unsigned IPA is not installable without appropriate signing. Simulator validation is not physical-device validation. No physical iPhone 17 Pro Max test is claimed by this report.
