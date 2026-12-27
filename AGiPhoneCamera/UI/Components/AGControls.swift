import SwiftUI

public struct AGShutterButton: View {
    public let mode: AGCameraMode
    public let isRecording: Bool
    public let isCapturing: Bool
    public let longExposureProgress: Double
    public let isLongExposureActive: Bool
    public let action: () -> Void

    public init(
        mode: AGCameraMode,
        isRecording: Bool,
        isCapturing: Bool,
        longExposureProgress: Double,
        isLongExposureActive: Bool,
        action: @escaping () -> Void
    ) {
        self.mode = mode
        self.isRecording = isRecording
        self.isCapturing = isCapturing
        self.longExposureProgress = longExposureProgress
        self.isLongExposureActive = isLongExposureActive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(AGTheme.bone.opacity(0.92), lineWidth: 3.2)
                    .frame(width: 78, height: 78)

                if isLongExposureActive {
                    Circle()
                        .trim(from: 0, to: CGFloat(longExposureProgress))
                        .stroke(AGTheme.amber, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 86, height: 86)
                }

                if mode == .video {
                    RoundedRectangle(cornerRadius: isRecording ? 8 : 31, style: .continuous)
                        .fill(AGTheme.danger)
                        .frame(width: isRecording ? 28 : 62, height: isRecording ? 28 : 62)
                        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: isRecording)
                } else {
                    Circle()
                        .fill(isLongExposureActive ? AGTheme.amber : AGTheme.bone)
                        .frame(width: isCapturing ? 54 : 64, height: isCapturing ? 54 : 64)
                        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: isCapturing)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode == .video ? (isRecording ? "Stop Video Recording" : "Start Video Recording") : "Capture Photo")
    }
}

public struct AGLabeledSlider: View {
    public let title: String
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public let format: (Double) -> String
    public var accent: Color = AGTheme.amber

    public init(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: @escaping (Double) -> String = { String(format: "%.0f%%", $0 * 100) },
        accent: Color = AGTheme.amber
    ) {
        self.title = title
        self._value = value
        self.range = range
        self.format = format
        self.accent = accent
    }

    public var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AGTheme.bone.opacity(0.9))
                Spacer()
                Text(format(value))
                    .font(AGTheme.readoutFont(size: 12))
                    .foregroundStyle(accent)
            }
            Slider(value: $value, in: range)
                .tint(accent)
        }
    }
}
