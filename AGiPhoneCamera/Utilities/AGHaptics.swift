import UIKit

@MainActor
public enum AGHaptics {
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    public static var isEnabled: Bool = true

    public static func prepare() {
        guard isEnabled else { return }
        lightImpact.prepare()
        selection.prepare()
    }

    public static func tick() {
        guard isEnabled else { return }
        selection.selectionChanged()
    }

    public static func detent() {
        guard isEnabled else { return }
        rigidImpact.impactOccurred(intensity: 0.72)
    }

    public static func shutter() {
        guard isEnabled else { return }
        mediumImpact.impactOccurred(intensity: 0.92)
    }

    public static func softTap() {
        guard isEnabled else { return }
        lightImpact.impactOccurred(intensity: 0.55)
    }

    public static func success() {
        guard isEnabled else { return }
        notification.notificationOccurred(.success)
    }

    public static func warning() {
        guard isEnabled else { return }
        notification.notificationOccurred(.warning)
    }

    public static func error() {
        guard isEnabled else { return }
        notification.notificationOccurred(.error)
    }
}
