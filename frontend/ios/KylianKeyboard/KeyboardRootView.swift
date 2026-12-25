import SwiftUI
import UIKit

struct KeyboardRootView: View {
    let model: KeyboardViewModel
    let nextKeyboard: (UIButton, UIEvent) -> Void

    @State private var isMenuOpen = false

    var body: some View {
        VStack(spacing: 0) {
            KeyboardToolbar(model: model, isMenuOpen: $isMenuOpen)
            ZStack {
                if model.showsEmoji {
                    EmojiPanel(model: model)
                } else {
                    KeySurface(model: model, nextKeyboard: nextKeyboard)
                }
            }
            .frame(height: model.metrics.height)
        }
        .overlay(alignment: .top) {
            if isMenuOpen {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .accessibilityHidden(true)
                ProfileMenu(selected: model.mode) {
                    model.select($0)
                    close()
                }
                .padding(.top, KeyboardToolbar.height - 2)
                .padding(.horizontal, 50)
                .transition(.scale(scale: 0.94, anchor: .top).combined(with: .opacity))
            }
        }
        .onChange(of: model.phase) { if model.isPillExpanded { isMenuOpen = false } }
        .onChange(of: model.suggestedFix) { isMenuOpen = false }
        .environment(\.colorScheme, model.isDark ? .dark : .light)
    }

    private func close() {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) { isMenuOpen = false }
    }
}

private struct ProfileMenu: View {
    let selected: TranscriptionMode
    let select: (TranscriptionMode) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let theme = KeyboardTheme(isDark: colorScheme == .dark)
        VStack(spacing: 2) {
            ForEach(TranscriptionMode.allCases) { mode in
                Button { select(mode) } label: {
                    HStack(spacing: 11) {
                        Image(systemName: mode.symbolName)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(theme.secondaryInk)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mode.title)
                                .font(.system(size: 16, weight: mode == selected ? .semibold : .regular))
                                .foregroundStyle(theme.ink)
                            Text(mode.shortHint)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.secondaryInk)
                        }
                        Spacer()
                        if mode == selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(theme.ink)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 50)
                    .background(
                        theme.ink.opacity(mode == selected ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == selected ? .isSelected : [])
            }
        }
        .padding(6)
        .background(
            colorScheme == .dark ? Color(white: 0.2) : .white,
            in: RoundedRectangle(cornerRadius: 19, style: .continuous)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.18), radius: 18, y: 7)
    }
}

private struct KeySurface: UIViewRepresentable {
    let model: KeyboardViewModel
    let nextKeyboard: (UIButton, UIEvent) -> Void

    func makeUIView(context: Context) -> KeySurfaceView {
        let view = KeySurfaceView()
        view.headroom = KeyboardToolbar.height
        view.actions = model.keyActions
        view.actions.globe = nextKeyboard
        return view
    }

    func updateUIView(_ view: KeySurfaceView, context: Context) {
        view.state = model.surface
    }
}

private struct EmojiPanel: UIViewRepresentable {
    let model: KeyboardViewModel

    func makeUIView(context: Context) -> EmojiPanelView {
        let view = model.makeEmojiPanel()
        view.isDark = model.isDark
        return view
    }

    func updateUIView(_ view: EmojiPanelView, context: Context) {
        view.isDark = model.isDark
    }
}
