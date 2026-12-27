import SwiftUI

public struct AGHistogramView: View {
    public let data: AGHistogramData

    public init(data: AGHistogramData) {
        self.data = data
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in
                drawChannel(data.red, color: Color.red.opacity(0.45), size: size, context: &context)
                drawChannel(data.green, color: Color.green.opacity(0.40), size: size, context: &context)
                drawChannel(data.blue, color: Color.blue.opacity(0.45), size: size, context: &context)
                drawChannel(data.luminance, color: AGTheme.bone.opacity(0.85), size: size, context: &context)
            }
            .frame(width: 132, height: 44)

            HStack(spacing: 8) {
                if data.shadowClipPercent > 0.5 {
                    Label(String(format: "%.0f%%", data.shadowClipPercent), systemImage: "triangle.fill")
                        .font(AGTheme.readoutFont(size: 9))
                        .foregroundStyle(Color.cyan)
                }
                Spacer()
                Text(String(format: "AVG %.0f%%", data.meanLuminance * 100))
                    .font(AGTheme.readoutFont(size: 9))
                    .foregroundStyle(AGTheme.muted)
                if data.highlightClipPercent > 0.5 {
                    Label(String(format: "%.0f%%", data.highlightClipPercent), systemImage: "exclamationmark.triangle.fill")
                        .font(AGTheme.readoutFont(size: 9))
                        .foregroundStyle(AGTheme.danger)
                }
            }
            .frame(width: 132)
        }
        .padding(8)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AGTheme.glassBorder, lineWidth: 0.7)
        )
    }

    private func drawChannel(_ values: [Float], color: Color, size: CGSize, context: inout GraphicsContext) {
        guard values.count > 1 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        let stepX = size.width / CGFloat(values.count - 1)
        for (i, v) in values.enumerated() {
            let x = CGFloat(i) * stepX
            let y = size.height - CGFloat(AGMath.clamp(Double(v), min: 0, max: 1)) * size.height
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }
}
