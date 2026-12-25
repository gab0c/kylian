import SwiftUI

/// The row above the keys: settings, the active profile, AI Compose and dictation. While the
/// microphone is on, the profile grows over all of it and becomes the equalizer.
struct KeyboardToolbar: View {
    let model: KeyboardViewModel
    @Binding var isMenuOpen: Bool

    @Environment(\.colorScheme) private var colorScheme

    static let height: CGFloat = 54
    private static let control: CGFloat = 40

    var body: some View {
        HStack(spacing: 8) {
            if !model.isPillExpanded {
                settings.transition(.opacity.combined(with: .move(edge: .leading)))
            }
            pill
            if !model.isPillExpanded {
                HStack(spacing: 8) {
                    MicrophoneButton(
                        symbol: "sparkles", fill: theme.key, ink: theme.compose,
                        label: "AI Compose", hint: "Say what you want written", hold: model.holdCompose,
                        tap: { model.start(.compose) }, onHold: { model.performHold(model.holdCompose) }
                    )
                    MicrophoneButton(
                        symbol: "mic.fill", fill: theme.ink, ink: theme.inverseInk,
                        label: "Dictate", hint: "Types what you say", hold: model.holdDictate,
                        tap: { model.start(.dictate) }, onHold: { model.performHold(model.holdDictate) }
                    )
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .padding(.horizontal, 6.5)
        .frame(height: Self.height)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: model.isPillExpanded)
        .animation(.easeOut(duration: 0.16), value: model.phase)
        .animation(.easeOut(duration: 0.16), value: model.canUndo)
        .animation(.easeOut(duration: 0.16), value: model.suggestedFix)
    }

    private var theme: KeyboardTheme { KeyboardTheme(isDark: colorScheme == .dark) }

    private var settings: some View {
        Link(destination: URL(string: "\(AppGroup.urlScheme)://settings")!) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(theme.ink)
                .frame(width: 36, height: Self.control)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Kylian settings")
    }

    // MARK: - The pill

    private var pill: some View {
        ZStack {
            switch model.phase {
            case .idle:
                if let fix = model.suggestedFix {
                    suggestion(fix).transition(.opacity)
                } else {
                    profile.transition(.opacity)
                }
            case .starting, .recording: listening.transition(.opacity)
            case .transcribing: working("Transcribing…").transition(.opacity)
            case .composing: working("Writing…").transition(.opacity)
            case .notice(let message): notice(message).transition(.opacity)
            case .error(let message, let recovery): failure(message, recovery).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.control)
        .background(theme.key, in: shape)
        .clipShape(shape)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 13, style: .continuous) }

    private var profile: some View {
        HStack(spacing: 0) {
            Button {
                HapticFeedback.keyTap()
                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) { isMenuOpen.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.mode.title)
                            .font(.system(size: model.isPreparingSpeech ? 14 : 16, weight: .medium))
                            .foregroundStyle(theme.ink)
                        if model.isPreparingSpeech {
                            Text("Getting Parakeet ready…")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.secondaryInk)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.secondaryInk)
                }
                .padding(.horizontal, 13)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Profile: \(model.mode.title)")
            .accessibilityHint("Opens the list of profiles")

            if model.canUndo {
                Rectangle().fill(theme.ink.opacity(0.12)).frame(width: 1, height: 20)
                Button(action: model.undo) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.ink)
                        .frame(width: 42)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Undo last dictation")
                .transition(.opacity)
            }
        }
    }

    private func suggestion(_ fix: DictationFix) -> some View {
        HStack(spacing: 0) {
            Text("Learn “\(fix.meant)”?")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 13)
                .accessibilityLabel(
                    fix.replaces ? "Always write \(fix.meant) for \(fix.heard)?" : "Listen for \(fix.meant)?"
                )
            choice("checkmark", "Learn", theme.compose, model.learnFix)
            choice("xmark", "Don't learn", theme.secondaryInk, model.declineFix)
        }
    }

    private func choice(
        _ symbol: String, _ label: String, _ ink: Color, _ action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 38)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var tint: Color { model.purpose == .compose ? theme.compose : theme.dictate }

    private var listening: some View {
        HStack(spacing: 10) {
            cancelButton
            if model.purpose == .compose {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.compose)
                    .accessibilityHidden(true)
            }
            EqualizerView(bands: model.bands, tint: tint)
                .frame(height: 26)
                .opacity(model.phase == .recording ? 1 : 0.35)
            Text(Duration.seconds(model.elapsedSeconds), format: .time(pattern: .minuteSecond))
                .font(.system(size: 14, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(theme.secondaryInk)
                .accessibilityLabel("Recorded \(model.elapsedSeconds) seconds")
            Button(action: model.finish) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(.white)
                    .frame(width: 11, height: 11)
                    .frame(width: 30, height: 30)
                    .background(tint, in: Circle())
                    .frame(width: 40, height: Self.control)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.phase != .recording)
            .accessibilityLabel(model.purpose == .compose ? "Stop and write" : "Stop and insert")
        }
        // Anywhere on the bars also finishes, so there is no small target to aim for.
        .contentShape(Rectangle())
        .onTapGesture { if model.phase == .recording { model.finish() } }
    }

    private func working(_ title: String) -> some View {
        HStack(spacing: 10) {
            cancelButton
            ProgressView().controlSize(.small).tint(tint)
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.ink)
            Spacer()
        }
    }

    private var cancelButton: some View {
        Button { model.cancel() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.secondaryInk)
                .frame(width: 38, height: Self.control)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel")
    }

    private func notice(_ message: String) -> some View {
        Button { model.dismissMessage() } label: {
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Dismisses this message")
    }

    private func failure(_ message: String, _ recovery: KeyboardViewModel.Recovery) -> some View {
        HStack(spacing: 4) {
            notice(message)
            if let host = recovery.appScreen {
                Link("Fix", destination: URL(string: "\(AppGroup.urlScheme)://\(host)")!)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                    .background(theme.dictate, in: Capsule())
                    .padding(.trailing, 7)
            } else {
                cancelButton
            }
        }
    }

    private var statusColor: Color {
        guard model.hasFullAccess else { return .orange }
        switch model.serverStatus {
        case .connected: return Color(red: 0.16, green: 0.76, blue: 0.45)
        case .unreachable: return theme.dictate
        case .unknown: return theme.secondaryInk.opacity(0.5)
        }
    }
}

struct KeyboardTheme {
    let isDark: Bool

    var key: Color { Color(isDark ? KeyColors.dark.key : KeyColors.light.key) }
    var ink: Color { isDark ? .white : .black }
    var inverseInk: Color { isDark ? .black : .white }
    var secondaryInk: Color { ink.opacity(0.55) }
    var dictate: Color { Color(red: 0.94, green: 0.33, blue: 0.22) }
    var compose: Color { isDark ? Color(red: 0.25, green: 0.61, blue: 1) : Color(red: 0, green: 0.48, blue: 1) }
}

/// A round button that does one thing when tapped and another when held.
private struct MicrophoneButton: View {
    let symbol: String
    let fill: Color
    let ink: Color
    let label: String
    let hint: String
    let hold: HoldAction
    let tap: () -> Void
    let onHold: () -> Void

    /// Set once the hold has done its job, so lifting the finger doesn't also count as a tap.
    @State private var wasHeld = false

    var body: some View {
        Button {
            if wasHeld { wasHeld = false } else { tap() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 40, height: 40)
                .background(fill, in: Circle())
                .contentShape(Circle().inset(by: -4))
        }
        .buttonStyle(PressedStyle { wasHeld = false })
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.38, maximumDistance: 24).onEnded { _ in
                guard hold != .nothing else { return }
                wasHeld = true
                onHold()
            }
        )
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityActions {
            if hold != .nothing { Button(hold.title, action: onHold) }
        }
    }
}

private struct PressedStyle: ButtonStyle {
    let onPress: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { onPress() }
            }
    }
}
