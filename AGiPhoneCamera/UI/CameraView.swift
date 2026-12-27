import SwiftUI

public struct CameraView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: AGSettingsStore
    @EnvironmentObject private var camera: AGCameraEngine
    @Environment(\.scenePhase) private var scenePhase

    @State private var baseZoomFactor: CGFloat = 1.0
    @State private var isPinchingZoom = false
    @State private var showReticles = false
    @State private var drawerDetentHeight: CGFloat = 260
    @State private var drawerDragOffset: CGFloat = 0

    public init() {}

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                AGTheme.obsidian.ignoresSafeArea()

                // MARK: Adaptive Viewfinder — Hardware Zero-Heat Preview OR GPU Metal Effects Preview
                let usingGPUViewfinder = settings.needsGPUViewfinder || appState.isLongExposureActive || appState.isAstroCapturing || appState.isPanoramaCapturing
                ZStack {
                    if usingGPUViewfinder {
                        AGMetalView(
                            image: appState.previewCIImage,
                            renderer: appState.renderer,
                            aspectRatio: settings.aspectRatio,
                            fitMode: settings.previewFitMode,
                            showZebra: settings.overlays.showZebra,
                            zebraThreshold: settings.overlays.zebraThreshold,
                            showClipping: settings.overlays.showClippingWarnings,
                            showPeaking: settings.overlays.showFocusPeaking
                        )
                        .ignoresSafeArea()
                    } else {
                        // ZERO GPU SHADER OVERHEAD: Apple native hardware compositor (ice-cold, true 60fps!)
                        IGHardwarePreviewView(camera: camera, fitMode: settings.previewFitMode)
                            .ignoresSafeArea()
                            .overlay {
                                // Subtle aspect-ratio crop frame guide so hardware preview matches saved rear/front crop
                                GeometryReader { pGeo in
                                    let disp = AGMath.imageDisplayRect(
                                        imageSize: camera.activePreviewImageSize,
                                        containerSize: pGeo.size,
                                        fitMode: settings.previewFitMode
                                    )
                                    let target = AGMath.aspectCropRect(for: disp.size, aspectRatio: settings.aspectRatio.ratio)
                                        .offsetBy(dx: disp.origin.x, dy: disp.origin.y)
                                    if abs(target.width - disp.width) > 2 || abs(target.height - disp.height) > 2 {
                                        Path { path in
                                            path.addRect(CGRect(origin: .zero, size: pGeo.size))
                                            path.addRect(target)
                                        }
                                        .fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true))
                                        .allowsHitTesting(false)
                                    }
                                }
                            }
                    }

                    if !camera.isAuthorized, let msg = camera.authorizationMessage {
                        VStack(spacing: 14) {
                            Image(systemName: "camera.metering.unknown")
                                .font(.system(size: 42))
                                .foregroundStyle(AGTheme.amber)
                            Text("Camera Permission Needed")
                                .font(.headline).foregroundStyle(AGTheme.bone)
                            Text(msg)
                                .font(.caption).foregroundStyle(AGTheme.muted)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 36)
                        }
                    }

                    // Composition Grids
                    AGGridOverlayView(mode: settings.overlays.gridMode)

                    // Gyro Horizon Level & Tiltmeter
                    if settings.overlays.showLevel {
                        AGHorizonLevelView(
                            rollDegrees: appState.motion.rollDegrees,
                            pitchDegrees: appState.motion.pitchDegrees,
                            isLevel: appState.motion.isLevel
                        )
                    }

                    // Independent AF & AE Reticles positioned accurately:
                    // - GPU preview (`AGMetalView`) crops to `aspectRatio` before fitting -> pass `aspectRatio.ratio`.
                    // - Hardware preview (`IGHardwarePreviewView`) displays full sensor with translucent mask -> pass `nil`.
                    let activeImgSize = camera.activePreviewImageSize
                    let activeCropRatio: Double? = usingGPUViewfinder ? settings.aspectRatio.ratio : nil
                    if let fp = camera.focusPoint, showReticles {
                        let screenFP = AGMath.cropAwareViewPoint(
                            fromNormalizedImagePoint: fp,
                            imageSize: activeImgSize,
                            aspectRatio: activeCropRatio,
                            containerSize: geo.size,
                            fitMode: settings.previewFitMode
                        )
                        AGReticleView(isExposure: false, isLocked: camera.isAFLocked)
                            .position(screenFP)
                            .gesture(
                                DragGesture(coordinateSpace: .named("viewfinder")).onChanged { val in
                                    if let p = AGMath.cropAwareNormalizedImagePoint(
                                        fromViewTap: val.location,
                                        imageSize: activeImgSize,
                                        aspectRatio: activeCropRatio,
                                        containerSize: geo.size,
                                        fitMode: settings.previewFitMode
                                    ) {
                                        camera.setSeparateFocusPoint(p, lock: true)
                                    }
                                }
                            )
                    }
                    if let ep = camera.exposurePoint, ep != camera.focusPoint, showReticles {
                        let screenEP = AGMath.cropAwareViewPoint(
                            fromNormalizedImagePoint: ep,
                            imageSize: activeImgSize,
                            aspectRatio: activeCropRatio,
                            containerSize: geo.size,
                            fitMode: settings.previewFitMode
                        )
                        AGReticleView(isExposure: true, isLocked: camera.isAELocked)
                            .position(screenEP)
                            .gesture(
                                DragGesture(coordinateSpace: .named("viewfinder")).onChanged { val in
                                    if let p = AGMath.cropAwareNormalizedImagePoint(
                                        fromViewTap: val.location,
                                        imageSize: activeImgSize,
                                        aspectRatio: activeCropRatio,
                                        containerSize: geo.size,
                                        fitMode: settings.previewFitMode
                                    ) {
                                        camera.setSeparateExposurePoint(p, lock: true)
                                    }
                                }
                            )
                    }

                    // Magnified Focus Loupe
                    if settings.overlays.showFocusLoupe {
                        AGFocusLoupeView(
                            image: appState.previewCIImage,
                            renderer: appState.renderer,
                            normalizedCenter: appState.currentLoupeCenter
                        )
                        .position(x: geo.size.width - 78, y: geo.size.height * 0.30)
                    }

                    // Timer Countdown Overlay
                    if appState.countdownRemaining > 0 {
                        Text("\(appState.countdownRemaining)")
                            .font(.system(size: 86, weight: .bold, design: .rounded))
                            .foregroundStyle(AGTheme.amber)
                            .shadow(color: .black.opacity(0.65), radius: 12)
                    }
                }
                .coordinateSpace(name: "viewfinder")
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        // Round-4 fix: crop-aware focus mapping matches whichever preview is actually displayed
                        // (cropped `AGMetalView` vs full-sensor masked `IGHardwarePreviewView`)!
                        guard let norm = AGMath.cropAwareNormalizedImagePoint(
                            fromViewTap: tap.location,
                            imageSize: camera.activePreviewImageSize,
                            aspectRatio: usingGPUViewfinder ? settings.aspectRatio.ratio : nil,
                            containerSize: geo.size,
                            fitMode: settings.previewFitMode
                        ) else { return }
                        appState.currentLoupeCenter = norm
                        if appState.selectedMode == .portrait {
                            settings.renderConfig.portrait.focusPointX = norm.x
                            settings.renderConfig.portrait.focusPointY = norm.y
                        }
                        camera.setFocusAndExposurePoint(norm)
                        withAnimation(.spring(response: 0.25)) { showReticles = true }
                        AGHaptics.softTap()
                    }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            if !isPinchingZoom {
                                isPinchingZoom = true
                                baseZoomFactor = camera.zoomFactor
                            }
                            camera.setZoomFactor(baseZoomFactor * value)
                        }
                        .onEnded { _ in
                            baseZoomFactor = camera.zoomFactor
                            isPinchingZoom = false
                        }
                )

                // MARK: Chrome Overlay (Top Bar + Drawers + Bottom Controls)
                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 14)
                        .padding(.top, max(8, geo.safeAreaInsets.top))

                    // Live Telemetry / Histogram Row
                    HStack(alignment: .top) {
                        if settings.overlays.showHistogram {
                            AGHistogramView(data: camera.liveHistogram)
                                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(camera.activePhysicalCameraName)
                                .font(AGTheme.readoutFont(size: 10, weight: .semibold))
                                .foregroundStyle(AGTheme.bone.opacity(0.85))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .agGlassPill()
                            if appState.videoEngine.isRecording {
                                let stats = appState.videoEngine.recordingStats
                                let actualFPS = stats.effectiveVideoFPS > 0.5 ? String(format: " · %.0ffps", stats.effectiveVideoFPS) : ""
                                HStack(spacing: 4) {
                                    Label(formatDuration(appState.videoEngine.recordedDurationSeconds) + actualFPS, systemImage: "record.circle.fill")
                                        .font(AGTheme.readoutFont(size: 11, weight: .bold))
                                        .foregroundStyle(AGTheme.danger)
                                    if stats.totalVideoDrops + stats.totalAudioDrops > 0 {
                                        Text("DROP \(stats.totalVideoDrops)v/\(stats.totalAudioDrops)a")
                                            .font(AGTheme.readoutFont(size: 9, weight: .bold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(AGTheme.danger, in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.black.opacity(0.75), in: Capsule())
                            }
                            if let toast = appState.statusToast {
                                Text(toast)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(AGTheme.amber, in: Capsule())
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                    // Optional TOP placement for draggable advanced panel (Styles / Beauty / Pro)
                    if settings.controlPanelPlacement == .top, let drawer = appState.activeDrawer {
                        draggableDrawerContainer(drawer: drawer, maxHeight: geo.size.height * 0.56)
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    Spacer()

                    // GCam Dual Exposure Live Sliders (Highlights & Shadows)
                    if settings.overlays.showDualExposureSliders && appState.activeDrawer == nil {
                        HStack {
                            Spacer()
                            VStack(spacing: 10) {
                                VStack(spacing: 2) {
                                    Image(systemName: "sun.max.fill").font(.system(size: 11)).foregroundStyle(AGTheme.amber)
                                    Slider(value: $settings.renderConfig.dualExposureHighlights, in: -1...1)
                                        .tint(AGTheme.amber)
                                        .frame(width: 96)
                                    Text("HL").font(AGTheme.readoutFont(size: 9, weight: .bold)).foregroundStyle(AGTheme.bone.opacity(0.8))
                                }
                                VStack(spacing: 2) {
                                    Image(systemName: "circle.lefthalf.filled").font(.system(size: 11)).foregroundStyle(AGTheme.bone)
                                    Slider(value: $settings.renderConfig.dualExposureShadows, in: -1...1)
                                        .tint(AGTheme.bone)
                                        .frame(width: 96)
                                    Text("SH").font(AGTheme.readoutFont(size: 9, weight: .bold)).foregroundStyle(AGTheme.bone.opacity(0.8))
                                }
                                if abs(settings.renderConfig.dualExposureHighlights) > 0.02 || abs(settings.renderConfig.dualExposureShadows) > 0.02 {
                                    Button("Reset") {
                                        settings.renderConfig.dualExposureHighlights = 0
                                        settings.renderConfig.dualExposureShadows = 0
                                        AGHaptics.softTap()
                                    }
                                    .font(AGTheme.readoutFont(size: 9, weight: .bold))
                                    .foregroundStyle(AGTheme.amber)
                                }
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(AGTheme.glassBorder, lineWidth: 0.6))
                            .padding(.trailing, 12)
                        }
                        .padding(.bottom, 8)
                    }

                    // Default BOTTOM placement: draggable 3-detent panel (Collapsed / Half / Expanded)
                    if settings.controlPanelPlacement == .bottom, let drawer = appState.activeDrawer {
                        draggableDrawerContainer(drawer: drawer, maxHeight: geo.size.height * 0.56)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 8)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // Bottom Ergonomic Control Deck
                    bottomDeck
                        .padding(.bottom, max(12, geo.safeAreaInsets.bottom))
                }
            }
            .animation(.spring(response: 0.30, dampingFraction: 0.84), value: appState.activeDrawer)
            .animation(.easeOut(duration: 0.2), value: appState.statusToast)
        }
        .onAppear { appState.onCameraViewAppear() }
        .onDisappear { appState.onCameraViewDisappear() }
        .onChange(of: appState.showingLibrary) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: appState.showingSettings) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: appState.showingLUTStudio) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: appState.selectedMode) { _, _ in appState.syncSubsystemPowerStates() }
        // Reconcile the depth-capable camera whenever a feature that needs native depth or
        // semantic segmentation mattes changes. The camera engine itself debounces no-op states.
        .onChange(of: settings.autoUnlockStyles3OnSave) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: settings.livePhotoEnabled) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: settings.renderConfig.beauty.isEnabled) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: settings.renderConfig.style.texturePreset.rawValue) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: settings.renderConfig.style.textureIntensity) { _, _ in appState.syncSubsystemPowerStates() }
        .onChange(of: camera.zoomFactor) { _, z in
            if !isPinchingZoom { baseZoomFactor = z }
        }
        .onChange(of: scenePhase) { _, phase in
            appState.handleScenePhase(phase)
        }
        .sheet(isPresented: $appState.showingLibrary) { AGLibraryView() }
        .sheet(isPresented: $appState.showingSettings) { AGSettingsView() }
        .sheet(isPresented: $appState.showingLUTStudio) { AGLUTStudioView() }
    }

    // MARK: Top Bar

    private var topBar: some View {
        let locked = appState.isCaptureSessionBusy
        return HStack(spacing: 6) {
            Button {
                appState.showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AGTheme.bone)
                    .frame(width: 34, height: 34)
                    .agGlassPill()
            }
            .disabled(locked)
            .opacity(locked ? 0.45 : 1.0)

            Button {
                let modes = AGFlashMode.allCases
                if let idx = modes.firstIndex(of: camera.flashMode) {
                    camera.setFlashMode(modes[(idx + 1) % modes.count])
                }
                AGHaptics.tick()
            } label: {
                Image(systemName: camera.flashMode.systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(camera.flashMode == .off ? AGTheme.bone : AGTheme.amber)
                    .frame(width: 34, height: 34)
                    .agGlassPill()
            }

            // Live Exposure Readout Pill
            Button {
                withAnimation { appState.activeDrawer = appState.activeDrawer == .pro ? nil : .pro }
            } label: {
                HStack(spacing: 5) {
                    Text(AGMath.formatShutterDuration(camera.currentShutterSeconds))
                    Text("ISO \(Int(camera.currentISO.rounded()))")
                    if abs(camera.exposureBias) > 0.04 {
                        Text(AGMath.formatEV(Double(camera.exposureBias)))
                            .foregroundStyle(AGTheme.amber)
                    }
                }
                .font(AGTheme.readoutFont(size: 10))
                .foregroundStyle(AGTheme.bone)
                .padding(.horizontal, 9).padding(.vertical, 8)
                .agGlassPill()
            }

            Spacer(minLength: 4)

            // RAW / Format quick cycle
            Button {
                let all = AGCaptureFormat.allCases
                if let idx = all.firstIndex(of: settings.captureFormat) {
                    settings.captureFormat = all[(idx + 1) % all.count]
                }
                AGHaptics.tick()
            } label: {
                Text(settings.captureFormat.rawValue)
                    .font(AGTheme.readoutFont(size: 10, weight: .bold))
                    .foregroundStyle(settings.captureFormat.isRAW ? .black : AGTheme.bone)
                    .padding(.horizontal, 8).padding(.vertical, 8)
                    .agGlassPill(highlighted: settings.captureFormat.isRAW)
            }
            .disabled(locked)
            .opacity(locked ? 0.45 : 1.0)

            // Aspect ratio quick cycle (also updates dynamicAspectRatio on square Center Stage sensor!)
            Button {
                let all = AGAspectRatio.allCases
                if let idx = all.firstIndex(of: settings.aspectRatio) {
                    let next = all[(idx + 1) % all.count]
                    settings.aspectRatio = next
                    if next != .oneOne && settings.centerStage.fullSquareSensor {
                        settings.centerStage.fullSquareSensor = false
                    }
                    if camera.activePosition == .front {
                        camera.applyDynamicAspectRatio(next)
                    }
                }
                AGHaptics.tick()
            } label: {
                Text(settings.aspectRatio.rawValue)
                    .font(AGTheme.readoutFont(size: 10, weight: .semibold))
                    .foregroundStyle(AGTheme.bone)
                    .padding(.horizontal, 7).padding(.vertical, 8)
                    .agGlassPill()
            }
            .disabled(locked)
            .opacity(locked ? 0.45 : 1.0)

            // Fit / Fill toggle (prevents unwanted zoomed crop on square front sensor)
            Button {
                settings.previewFitMode = (settings.previewFitMode == .fit) ? .fill : .fit
                AGHaptics.softTap()
            } label: {
                Image(systemName: settings.previewFitMode == .fit ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AGTheme.bone)
                    .frame(width: 32, height: 32)
                    .agGlassPill()
            }

            // One-tap Reset button whenever any filter/beauty/effect is active
            if settings.needsGPUViewfinder && !locked {
                Button {
                    settings.resetAllToStockDefaults()
                    appState.applyHardwareSettingsToCamera()
                    appState.syncSubsystemPowerStates()
                    appState.showToast("Reset to Stock Camera (0 GPU load)")
                    AGHaptics.detent()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 32, height: 32)
                        .background(AGTheme.amber, in: Circle())
                }
            }

            // Live Histogram Toggle
            Button {
                withAnimation { settings.overlays.showHistogram.toggle() }
                appState.syncSubsystemPowerStates()
                AGHaptics.softTap()
            } label: {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(settings.overlays.showHistogram ? .black : AGTheme.bone)
                    .frame(width: 32, height: 32)
                    .agGlassPill(highlighted: settings.overlays.showHistogram)
            }
        }
    }

    // MARK: Bottom Deck

    private var bottomDeck: some View {
        VStack(spacing: 10) {
            // Quick Drawer Pills (Styles 3 Photos toggle, Styles, Beauty, Pro)
            HStack(spacing: 6) {
                Button {
                    settings.autoUnlockStyles3OnSave.toggle()
                    settings.save()
                    appState.syncSubsystemPowerStates()
                    appState.showToast(settings.autoUnlockStyles3OnSave ? "Styles 3 Photos Unlock: ON" : "Styles 3 Photos Unlock: OFF")
                    AGHaptics.softTap()
                } label: {
                    Label("S3 Auto", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(settings.autoUnlockStyles3OnSave ? .black : AGTheme.bone)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .agGlassPill(highlighted: settings.autoUnlockStyles3OnSave)
                }
                quickPill(title: "Styles", icon: "swatchpalette", drawer: .styles, active: appState.activeDrawer == .styles || settings.renderConfig.style.hasActiveEffect)
                quickPill(title: "Beauty", icon: "face.smiling", drawer: .beauty, active: appState.activeDrawer == .beauty || settings.renderConfig.beauty.isEnabled)
                quickPill(title: "Pro", icon: "slider.horizontal.3", drawer: .pro, active: appState.activeDrawer == .pro)
            }

            // Lens Selector Rail (0.5×, 1×, 2×, 4×, 8×) — locked while capturing
            let captureBusy = appState.isCaptureSessionBusy
            HStack(spacing: 6) {
                let rearLenses = camera.capabilityReport.availableLenses.filter { $0.position == .back }
                if camera.activePosition == .front {
                    // The front camera has one physical lens; these are honest digital crop steps.
                    ForEach([1.0, 1.2, 1.5, 2.0].filter { CGFloat($0) <= camera.maxZoomFactor }, id: \.self) { factor in
                        let isSelected = abs(camera.zoomFactor - CGFloat(factor)) < 0.06
                        Button {
                            guard !captureBusy else { return }
                            camera.setZoomFactor(CGFloat(factor), animated: true)
                        } label: {
                            Text(String(format: "%.1f×", factor))
                                .font(AGTheme.readoutFont(size: 12, weight: .bold))
                                .foregroundStyle(isSelected ? .black : AGTheme.bone)
                                .frame(width: 40, height: 32)
                                .background(isSelected ? AGTheme.amber : Color.black.opacity(0.5), in: Circle())
                                .overlay(Circle().strokeBorder(isSelected ? AGTheme.amber : AGTheme.glassBorder, lineWidth: 0.7))
                        }
                        .disabled(captureBusy)
                    }
                } else if rearLenses.isEmpty {
                    Text("Camera initializing…")
                        .font(AGTheme.readoutFont(size: 10))
                        .foregroundStyle(AGTheme.muted)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                } else {
                    ForEach(rearLenses) { lens in
                        let isSelected = camera.activePosition == .back && (camera.activeLens?.id == lens.id || (camera.activeLens == nil && lens.displayName == "1×"))
                        Button {
                            guard !captureBusy else { return }
                            camera.selectLens(lens)
                        } label: {
                            Text(lens.displayName)
                                .font(AGTheme.readoutFont(size: 12, weight: .bold))
                                .foregroundStyle(isSelected ? .black : AGTheme.bone)
                                .frame(width: 40, height: 32)
                                .background(isSelected ? AGTheme.amber : Color.black.opacity(0.5), in: Circle())
                                .overlay(Circle().strokeBorder(isSelected ? AGTheme.amber : AGTheme.glassBorder, lineWidth: 0.7))
                        }
                        .disabled(captureBusy)
                    }
                }
            }
            .opacity(captureBusy ? 0.45 : 1.0)

            // Mode Rail — locked while recording / stacking / Panorama active
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(AGCameraMode.primaryModes) { mode in
                        let active = appState.selectedMode == mode
                        Button {
                            appState.switchMode(mode)
                        } label: {
                            Text(mode.rawValue.uppercased())
                                .font(AGTheme.readoutFont(size: 11, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? AGTheme.amber : AGTheme.bone.opacity(0.7))
                                .tracking(0.8)
                        }
                        .disabled(captureBusy && !active)
                    }
                }
                .padding(.horizontal, 20)
            }
            .opacity(captureBusy ? 0.45 : 1.0)

            // Shutter Row (Library Thumb · Shutter · Flip Camera)
            HStack {
                Button {
                    appState.showingLibrary = true
                } label: {
                    Group {
                        if let thumb = appState.library.latestThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: "photo.on.rectangle")
                                .font(.title3)
                                .foregroundStyle(AGTheme.bone)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(AGTheme.surfaceElevated)
                        }
                    }
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(AGTheme.glassBorder, lineWidth: 1)
                    )
                }
                .disabled(captureBusy)
                .opacity(captureBusy ? 0.45 : 1.0)

                Spacer()

                if appState.activeCaptureOperation == .focusStack {
                    Button {
                        appState.cancelFocusStack()
                    } label: {
                        Text("CANCEL")
                            .font(AGTheme.readoutFont(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(AGTheme.danger, in: Capsule())
                    }
                } else if appState.selectedMode == .panorama && appState.isPanoramaCapturing {
                    Button {
                        appState.addPanoramaSampleFrame()
                    } label: {
                        Text("+ FRAME (\(appState.panoramaFramesCount))")
                            .font(AGTheme.readoutFont(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(AGTheme.amber, in: Capsule())
                    }
                }

                AGShutterButton(
                    mode: appState.selectedMode,
                    isRecording: appState.videoEngine.isRecording,
                    isCapturing: appState.isCapturing,
                    longExposureProgress: appState.isAstroCapturing ? appState.astroProgress : appState.longExposureProgress,
                    isLongExposureActive: appState.isLongExposureActive || appState.isAstroCapturing
                ) {
                    appState.triggerShutter()
                }

                Spacer()

                Button {
                    guard !captureBusy else { return }
                    camera.toggleFrontRearCamera()
                    if appState.selectedMode == .video {
                        camera.applyVideoColorProfile(settings.videoColorProfile, resolution: settings.videoResolution, fps: settings.videoFPS, stabilizationEnabled: settings.videoStabilizationEnabled)
                    }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(AGTheme.bone)
                        .frame(width: 52, height: 52)
                        .background(Color.black.opacity(0.46), in: Circle())
                        .overlay(Circle().strokeBorder(AGTheme.glassBorder, lineWidth: 0.8))
                }
                .disabled(captureBusy)
                .opacity(captureBusy ? 0.45 : 1.0)
            }
            .padding(.horizontal, 28)
            .padding(.top, 2)
        }
        .padding(.top, 10)
        .background(
            LinearGradient(colors: [.clear, Color.black.opacity(0.72), Color.black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func quickPill(title: String, icon: String, drawer: AGDrawerType, active: Bool) -> some View {
        Button {
            AGHaptics.softTap()
            withAnimation {
                appState.activeDrawer = (appState.activeDrawer == drawer) ? nil : drawer
            }
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? .black : AGTheme.bone)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .agGlassPill(highlighted: active)
        }
    }

    @ViewBuilder
    private func draggableDrawerContainer(drawer: AGDrawerType, maxHeight: CGFloat) -> some View {
        let isTop = (settings.controlPanelPlacement == .top)
        let collapsed: CGFloat = 128
        let half: CGFloat = min(260, maxHeight * 0.65)
        let expanded: CGFloat = min(430, maxHeight)
        let liveHeight = AGMath.clamp(Double(drawerDetentHeight + drawerDragOffset), min: Double(collapsed - 10), max: Double(expanded + 20))

        VStack(spacing: 4) {
            Capsule()
                .fill(Color.white.opacity(0.38))
                .frame(width: 40, height: 5)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { val in
                            drawerDragOffset = isTop ? val.translation.height : -val.translation.height
                        }
                        .onEnded { val in
                            let delta = isTop ? val.translation.height : -val.translation.height
                            let target = drawerDetentHeight + delta
                            let snaps = [collapsed, half, expanded]
                            let nearest = snaps.min(by: { abs($0 - target) < abs($1 - target) }) ?? half
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                drawerDetentHeight = nearest
                                drawerDragOffset = 0
                            }
                            AGHaptics.tick()
                        }
                )

            Group {
                switch drawer {
                case .styles: AGStylesDrawer()
                case .beauty: AGBeautyDrawer()
                case .pro: AGProDrawer()
                }
            }
            .frame(maxHeight: CGFloat(liveHeight))
            .clipped()
        }
        .background(AGTheme.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(AGTheme.glassBorder, lineWidth: 0.8))
    }

    private func formatDuration(_ sec: Double) -> String {
        let total = Int(sec.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
