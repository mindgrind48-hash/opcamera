# OPcamera — iPhone 17 Pro Max Physical-Device Test Checklist

**Device:** iPhone 17 Pro Max  
**Purpose:** Validate hardware behavior that simulator tests cannot establish. Record the iOS version, OPcamera build commit, test date, available storage, and ambient/device thermal state with every test session.

## Evidence rules

- Mark a test **PASS** only after performing it on the physical iPhone and inspecting the saved output.
- Mark unsupported hardware/API combinations **NOT AVAILABLE**, with the capability query or iOS message that explains why.
- Mark a test **FAIL** when the preview, output, metadata, saved file, or application behavior differs from the expected result.
- For every failure, preserve a screen recording, example photo/video, app log, reproduction steps, and the exact app commit.
- A simulator build, successful compile, or unsigned IPA is not physical-device evidence.

## 1. Install, launch, and permissions

- [ ] Install a correctly signed OPcamera build. Record bundle identifier and version.
- [ ] First launch completes without crash, blank preview, stuck loading state, or repeated permission prompt.
- [ ] Grant camera permission; confirm the preview starts and photo capture works.
- [ ] Deny camera permission; confirm a clear explanation and a recoverable route to iOS Settings.
- [ ] Grant microphone permission independently; record video and verify audible microphone audio.
- [ ] Deny microphone permission while allowing camera; verify video still records silently and the UI clearly reports missing microphone audio.
- [ ] Grant Photos add-only access; verify save confirmation matches the actual Photos result.
- [ ] Deny Photos access; verify the local vault still behaves as documented and the app does not claim the item was saved to Photos.
- [ ] Grant motion permission where requested; verify level/horizon indicators degrade gracefully if denied.

## 2. Cameras, lenses, orientation, and preview

- [ ] Test rear Main, Ultra Wide, and each telephoto option that the device/API reports as available.
- [ ] Test the front camera, including Center Stage / square-sensor behavior where available.
- [ ] Switch front/rear cameras repeatedly, including rapid consecutive switches; verify no stale frames, frozen session, wrong lens label, or crash.
- [ ] Verify each lens button selects the actual requested camera and that unavailable lenses are not offered as working controls.
- [ ] Test 0.5×, 1×, 2×, 3×, and other advertised zoom stops; verify transitions are smooth and the lens/zoom readout is truthful.
- [ ] Compare the preview framing with the saved photo for every lens and zoom stop. Check all four image edges for unexpected crop or padding.
- [ ] Test portrait, landscape-left, and landscape-right before capture.
- [ ] Test front-camera mirroring on and off; verify preview and saved image follow the stated setting.
- [ ] Rotate the device while preview is active; verify the preview remains upright and correctly framed.
- [ ] Confirm no preview stretch, 90°/180° error, stale transform, or aspect-ratio jump.
- [ ] Verify Dynamic Island, status bar, home indicator, and safe-area controls do not overlap or leave visible buttons unreachable.

## 3. Photo capture and image quality

- [ ] Capture HEIF and JPEG photos at every offered resolution.
- [ ] Inspect saved dimensions, orientation, color, lens metadata, and timestamp.
- [ ] Test 12MP/24MP/48MP selections only where the active camera format supports them; confirm actual output dimensions.
- [ ] Test RAW and ProRAW only where the device and selected output format report support. Verify the DNG opens and retains expected metadata.
- [ ] Compare live preview with the final rendered photo for exposure, crop, zoom, mirroring, white balance, and orientation.
- [ ] Test autofocus and tap-to-focus at near, medium, and far distances.
- [ ] Test manual focus through the full usable range; verify the displayed focus value tracks the camera device.
- [ ] Test exposure compensation, ISO, shutter duration, and white balance where supported; verify each setting changes the captured result.
- [ ] Test flash and torch on/off/auto where available.
- [ ] Test exposure bracketing and HDR modes; verify bracket count, output readability, and no misleading success message.
- [ ] Test Live Photo capture; verify both still image and paired MOV are present in the local vault and that Photos recognizes the asset as a Live Photo.
- [ ] Force-quit immediately after capture and relaunch; verify saved photos and paired resources remain readable.

## 4. Panorama and Focus Stack

- [ ] Capture a short panorama with clear overlap; inspect seams, horizon, crop, exposure continuity, and output dimensions.
- [ ] Test panorama cancellation, too little overlap, rapid movement, and app backgrounding.
- [ ] Capture a two-frame Focus Stack; verify it retains full 12MP input dimensions when the memory plan permits it.
- [ ] Capture a stack at the maximum selectable bracket count; verify the output dimensions and memory-safe notice.
- [ ] Confirm the focus-stack result is visibly fused rather than simply one source frame.
- [ ] Test a moving subject, low light, low texture, and failed focus-lock retry; verify a clear failure instead of a false “saved” state.
- [ ] Monitor memory use and thermal state during repeated stacks; verify the app remains responsive and returns to a safe state after cancellation/failure.

## 5. Video, audio, codec, and rotation

- [ ] Test every resolution/frame-rate/codec/color-profile combination shown as available; record actual output dimensions, frame rate, codec, and bit depth.
- [ ] Test H.264 and HEVC selections independently; verify the saved file really uses the selected codec.
- [ ] Test HDR/Log formats only when the active hardware format reports support; inspect transfer function/color metadata and playback.
- [ ] Verify audio is present when microphone access is granted and absent only when permission is denied.
- [ ] Check A/V synchronization at the beginning and end of a longer recording.
- [ ] Record portrait and landscape clips. Rotate the device during a recording and inspect the entire output for orientation, cropping, stretched frames, or a change in playback orientation.
- [ ] In the metadata-rotation path, verify whether the app intentionally locks orientation for a clip or clearly indicates its behavior. The writer-input transform is set before writing and cannot be changed after writing starts.
- [ ] Repeat with effects/GPU video processing enabled; inspect frame geometry and rotation separately from the metadata path.
- [ ] Stop immediately after start, stop during heavy movement, and stop while the writer is under load; verify every returned file is finalized and playable.
- [ ] Record for at least 10 minutes, then for a longer normal-use session; inspect drops, audio gaps, file size, playback, and memory growth.
- [ ] Test interruptions: phone call, Siri, control-center changes, app background/foreground, screen lock, and route changes where applicable.
- [ ] Test rapid start/stop taps; verify no duplicate writer, stuck “finishing” state, or corrupt partial file.
- [ ] Check thermal response during high-resolution/high-frame-rate recording and verify a clear warning or graceful degradation.

## 6. Vault, Photos, export, and storage failures

- [ ] Verify each photo has a readable rendered file, untouched original where promised, RAW companion where captured, and recipe/metadata sidecar.
- [ ] Edit an image, save the edit, force-quit during/after save, and relaunch; verify the original remains unchanged and the index points to a valid rendered version.
- [ ] Delete an item; verify it disappears from the library and all associated files are either removed or recorded for cleanup.
- [ ] Test duplicate filenames, repeated exports, and file-name collision handling.
- [ ] Test Photos export success and denied/failed authorization; verify local vault success is not confused with Photos success.
- [ ] Test Live Photo saving to Photos; verify the paired video resource is retained.
- [ ] Fill available storage or simulate a storage write failure where practical; verify capture/edit returns an error without publishing a corrupt vault item.
- [ ] Relaunch after forced termination during capture/save/edit/delete; inspect index, sidecar, original, rendered, RAW, and paired-video consistency.
- [ ] Test external storage only if it is a supported product feature on this hardware/OS; verify bookmark/access recovery after disconnect/reconnect.

## 7. Stress, lifecycle, and final sign-off

- [ ] Perform at least 50 mixed photo captures and repeated front/rear/lens switches.
- [ ] Perform multiple consecutive video sessions with different configurations.
- [ ] Background and foreground the app repeatedly during preview, idle, and after completed capture.
- [ ] Trigger cancellation in panorama, Focus Stack, and other long-running processing operations.
- [ ] Observe thermal and memory behavior during a 20–30 minute mixed workload.
- [ ] Check that no capture session remains active after leaving the camera or closing the app.
- [ ] Confirm saved items remain accessible after device reboot and OPcamera relaunch.
- [ ] Record outstanding issues with severity, exact reproduction, logs, and sample media.

## Result summary

| Test area | Result (PASS / FAIL / N/A / NOT RUN) | Evidence / issue ID |
|---|---|---|
| Install and permissions |  |  |
| Cameras and preview geometry |  |  |
| Photo capture and metadata |  |  |
| RAW / ProRAW capability |  |  |
| Live Photos |  |  |
| Panorama |  |  |
| Focus Stack and memory |  |  |
| Video formats and codecs |  |  |
| Video rotation during recording |  |  |
| Audio and A/V sync |  |  |
| Vault and Photos persistence |  |  |
| Storage failure recovery |  |  |
| Thermal and lifecycle stress |  |  |

**Do not sign off the release while any P0/P1 issue remains, or while photo/video output integrity and vault recovery have not been checked on the physical device.**
