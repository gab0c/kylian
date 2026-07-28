import AppKit
import SwiftUI

@MainActor
final class FloatingPillPresenter: PillPresenting {
    private let model = FloatingPillModel()
    private let targetScreenContext: TargetScreenContext
    private lazy var panel: NonActivatingPanel = makePanel()

    init(targetScreenContext: TargetScreenContext) {
        self.targetScreenContext = targetScreenContext
    }

    func present(_ state: DictationState) {
        model.state = state
        guard state != .idle else {
            panel.orderOut(nil)
            return
        }

        positionPanel()
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NonActivatingPanel {
        let panel = NonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = NSHostingView(rootView: FloatingPillView(model: model))
        return panel
    }

    private func positionPanel() {
        guard let screen = targetScreenContext.resolveScreen()
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            return
        }

        let visibleFrame = screen.visibleFrame
        let panelFrame = panel.frame
        let origin = NSPoint(
            x: visibleFrame.midX - panelFrame.width / 2,
            y: visibleFrame.minY + 72
        )
        panel.setFrameOrigin(origin)
    }
}

private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class FloatingPillModel: ObservableObject {
    @Published var state: DictationState = .idle
}

private struct FloatingPillView: View {
    @ObservedObject var model: FloatingPillModel

    var body: some View {
        HStack(spacing: 12) {
            content
        }
        .padding(.horizontal, 18)
        .frame(width: 300, height: 64)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule()
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        }
        .padding(2)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .recording(let feedback, let mode):
            Image(systemName: mode.recordingSystemImage)
                .foregroundStyle(.red)
            WaveformView(levels: feedback.levels)
                .frame(maxWidth: .infinity)
            Text(feedback.elapsed.durationText)
                .font(.system(.callout, design: .monospaced).weight(.medium))
                .monospacedDigit()
        case .processing(let mode):
            ProcessingGlyph(mode: mode)
                .frame(maxWidth: .infinity)
        case .inserted:
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
            Text("Inserted")
                .font(.callout.weight(.medium))
        case .usedRawTranscription:
            Image(systemName: "waveform.badge.minus")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Used raw transcription")
                .font(.callout.weight(.medium))
        case .copiedToClipboard:
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "clipboard")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
                    .background(.regularMaterial, in: Circle())
                    .offset(x: 5, y: 4)
            }
            Text("Copied to clipboard")
                .font(.callout.weight(.medium))
        case .cancelled:
            Image(systemName: "xmark")
                .foregroundStyle(.secondary)
            Text("Cancelled")
                .font(.callout.weight(.medium))
        case .composeFailed(let message):
            Image(systemName: DictationMode.aiCompose.recordingSystemImage)
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout.weight(.medium))
                .lineLimit(2)
        case .fatalFailure(let message):
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout.weight(.medium))
                .lineLimit(2)
        }
    }
}

private extension DictationMode {
    var recordingSystemImage: String {
        switch self {
        case .standard:
            "mic.fill"
        case .aiCompose:
            "square.and.pencil"
        }
    }

    var processingSystemImage: String {
        switch self {
        case .standard:
            "waveform"
        case .aiCompose:
            "square.and.pencil"
        }
    }
}

private struct ProcessingGlyph: View {
    let mode: DictationMode
    @State private var isPulsing = false

    var body: some View {
        Image(systemName: mode.processingSystemImage)
            .font(.title2.weight(.semibold))
            .foregroundStyle(.tint)
            .scaleEffect(isPulsing ? 1.08 : 0.92)
            .opacity(isPulsing ? 1 : 0.62)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}

private struct WaveformView: View {
    let levels: [Double]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(levels.suffix(18).enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: max(4, 34 * level))
            }
        }
        .frame(height: 38)
        .accessibilityHidden(true)
    }
}

private extension TimeInterval {
    var durationText: String {
        let wholeSeconds = max(Int(self), 0)
        return String(format: "%d:%02d", wholeSeconds / 60, wholeSeconds % 60)
    }
}
