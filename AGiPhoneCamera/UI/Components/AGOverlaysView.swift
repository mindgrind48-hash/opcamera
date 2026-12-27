import SwiftUI

public struct AGGridOverlayView: View {
    public let mode: AGGridMode

    public init(mode: AGGridMode) {
        self.mode = mode
    }

    public var body: some View {
        Canvas { context, size in
            let line = Color.white.opacity(0.28)
            var path = Path()

            switch mode {
            case .off:
                return
            case .thirds:
                for i in 1...2 {
                    let x = size.width * CGFloat(i) / 3.0
                    let y = size.height * CGFloat(i) / 3.0
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                }
            case .golden:
                let r1: CGFloat = 0.382
                let r2: CGFloat = 0.618
                for r in [r1, r2] {
                    path.move(to: CGPoint(x: size.width * r, y: 0)); path.addLine(to: CGPoint(x: size.width * r, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height * r)); path.addLine(to: CGPoint(x: size.width, y: size.height * r))
                }
            case .crosshair:
                let mx = size.width * 0.5
                let my = size.height * 0.5
                path.move(to: CGPoint(x: mx - 24, y: my)); path.addLine(to: CGPoint(x: mx + 24, y: my))
                path.move(to: CGPoint(x: mx, y: my - 24)); path.addLine(to: CGPoint(x: mx, y: my + 24))
            }
            context.stroke(path, with: .color(line), lineWidth: 0.7)
        }
        .allowsHitTesting(false)
    }
}

public struct AGHorizonLevelView: View {
    public let rollDegrees: Double
    public let pitchDegrees: Double
    public let isLevel: Bool

    public init(rollDegrees: Double, pitchDegrees: Double, isLevel: Bool) {
        self.rollDegrees = rollDegrees
        self.pitchDegrees = pitchDegrees
        self.isLevel = isLevel
    }

    public var body: some View {
        ZStack {
            // Fixed center reference ticks
            HStack(spacing: 56) {
                Rectangle().fill(isLevel ? AGTheme.amber : Color.white.opacity(0.45)).frame(width: 24, height: 1.5)
                Rectangle().fill(isLevel ? AGTheme.amber : Color.white.opacity(0.45)).frame(width: 24, height: 1.5)
            }
            // Rotating gyro horizon bar
            Rectangle()
                .fill(isLevel ? AGTheme.amber : Color.white.opacity(0.75))
                .frame(width: isLevel ? 104 : 52, height: 1.5)
                .rotationEffect(.degrees(-rollDegrees))
                .offset(y: CGFloat(AGMath.clamp(pitchDegrees, min: -12, max: 12)) * 1.4)
                .animation(.easeOut(duration: 0.08), value: rollDegrees)
        }
        .allowsHitTesting(false)
    }
}

public struct AGReticleView: View {
    public let isExposure: Bool
    public let isLocked: Bool

    public init(isExposure: Bool, isLocked: Bool) {
        self.isExposure = isExposure
        self.isLocked = isLocked
    }

    public var body: some View {
        Group {
            if isExposure {
                ZStack {
                    Circle()
                        .strokeBorder(AGTheme.amber, lineWidth: isLocked ? 2.0 : 1.4)
                        .frame(width: 54, height: 54)
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(AGTheme.amber)
                }
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isLocked ? AGTheme.amber : Color.white, lineWidth: isLocked ? 2.0 : 1.3)
                        .frame(width: 62, height: 62)
                    if isLocked {
                        Text("AF")
                            .font(AGTheme.readoutFont(size: 9, weight: .bold))
                            .foregroundStyle(AGTheme.amber)
                            .offset(y: -40)
                    }
                }
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 3)
    }
}

public struct AGFocusLoupeView: View {
    public let image: CIImage?
    public let renderer: AGMetalRenderer
    public let normalizedCenter: CGPoint

    public init(image: CIImage?, renderer: AGMetalRenderer, normalizedCenter: CGPoint) {
        self.image = image
        self.renderer = renderer
        self.normalizedCenter = normalizedCenter
    }

    public var body: some View {
        Group {
            if let cropped = magnifiedUIImage() {
                Image(uiImage: cropped)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 112, height: 112)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(AGTheme.amber, lineWidth: 2))
                    .overlay(
                        Path { p in
                            p.move(to: CGPoint(x: 56, y: 44)); p.addLine(to: CGPoint(x: 56, y: 68))
                            p.move(to: CGPoint(x: 44, y: 56)); p.addLine(to: CGPoint(x: 68, y: 56))
                        }.stroke(AGTheme.amber.opacity(0.8), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.6), radius: 10)
            }
        }
    }

    private func magnifiedUIImage() -> UIImage? {
        guard let image else { return nil }
        let ext = image.extent
        let cropSize = min(ext.width, ext.height) * 0.16
        let cx = ext.origin.x + ext.width * normalizedCenter.x
        let cy = ext.origin.y + ext.height * (1.0 - normalizedCenter.y)
        let rect = CGRect(x: cx - cropSize * 0.5, y: cy - cropSize * 0.5, width: cropSize, height: cropSize)
            .intersection(ext)
        guard !rect.isEmpty, let cg = renderer.renderToCGImage(image, extent: rect) else { return nil }
        return UIImage(cgImage: cg)
    }
}
