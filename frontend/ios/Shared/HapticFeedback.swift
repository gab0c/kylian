import UIKit

@MainActor
public enum HapticFeedback {
    public static func startListening() {
        guard SharedStore.shared.enableHaptics else { return }
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred(intensity: 0.85)
    }

    public static func stopListening() {
        guard SharedStore.shared.enableHaptics else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.7)
    }

    /// Kept, because making one for every key would delay the tap when typing fast.
    private static let keyGenerator = UIImpactFeedbackGenerator(style: .light)

    public static func keyTap() {
        guard SharedStore.shared.enableHaptics else { return }
        keyGenerator.impactOccurred(intensity: 0.45)
        keyGenerator.prepare()
    }

    public static func inserted() {
        guard SharedStore.shared.enableHaptics else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    public static func error() {
        guard SharedStore.shared.enableHaptics else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.error)
    }
}
