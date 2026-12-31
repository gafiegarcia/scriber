import Combine
import SwiftUI
#if SWIFT_PACKAGE
import ScriberCore
#endif

@MainActor
final class ToastPresenter: ObservableObject {
    @Published private(set) var toasts: [Toast] = []

    private var expiries: [UUID: Task<Void, Never>] = [:]
    private var undoObserver: AnyCancellable?

    init() {
        undoObserver = NotificationCenter.default
            .publisher(for: .NSUndoManagerDidUndoChange)
            .sink { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self,
                          let undone = (notification.object as? UndoManager)?.redoActionName
                    else { return }
                    self.toasts
                        .filter { $0.undoActionName == undone }
                        .forEach { self.dismiss($0.id) }
                }
            }
    }

    func post(_ toast: Toast) {
        let replaced = Set(toasts.map(\.id))
        toasts = ToastStack.posting(toast, onto: toasts)
        replaced.subtracting(toasts.map(\.id)).forEach { expiries.removeValue(forKey: $0)?.cancel() }
        expiries[toast.id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(toast.duration))
            guard !Task.isCancelled else { return }
            self?.dismiss(toast.id)
        }
    }

    func dismiss(_ id: UUID) {
        expiries[id]?.cancel()
        expiries[id] = nil
        toasts.removeAll { $0.id == id }
    }

    func cancelAll() {
        expiries.values.forEach { $0.cancel() }
        expiries.removeAll()
        toasts.removeAll()
    }
}

struct ToastStackView: View {
    @EnvironmentObject private var presenter: ToastPresenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(ToastStack.visible(presenter.toasts)) { toast in
                    ToastView(toast: toast)
                        .glassEffectTransition(reduceMotion ? .identity : .materialize)
                        .transition(.opacity)
                }
            }
        }
        .padding(16)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: presenter.toasts)
        .allowsHitTesting(false)
    }
}

private struct ToastView: View {
    let toast: Toast

    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(toast.title)
                if let hint = toast.hint {
                    Text(hint)
                }
            }
        } icon: {
            Image(systemName: toast.systemImage)
        }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular.tint(toast.tone.glassTint), in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(toast.accessibilityIdentifier)
    }
}

/// Lives outside `ScriberCore` to keep it free of SwiftUI; shared with the pill so outcomes match.
extension ToastTone {
    var accent: Color? {
        switch self {
        case .success: .green
        case .warning: .orange
        case .failure: .red
        case .neutral: nil
        }
    }

    var glassTint: Color { accent?.opacity(0.18) ?? .clear }
}
