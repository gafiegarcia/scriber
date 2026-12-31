import Foundation

public enum ToastTone: Hashable, Sendable {
    case success
    case warning
    case failure
    case neutral
}

public struct Toast: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let hint: String?
    public let systemImage: String
    public let tone: ToastTone
    public let duration: TimeInterval
    public let accessibilityIdentifier: String
    public let undoActionName: String?

    public init(
        id: UUID = UUID(),
        title: String,
        hint: String? = nil,
        systemImage: String,
        tone: ToastTone,
        duration: TimeInterval,
        accessibilityIdentifier: String,
        undoActionName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.hint = hint
        self.systemImage = systemImage
        self.tone = tone
        self.duration = duration
        self.accessibilityIdentifier = accessibilityIdentifier
        self.undoActionName = undoActionName
    }

    public static func transcriptCopied(id: UUID = UUID()) -> Toast {
        Toast(
            id: id,
            title: "Transcript copied",
            systemImage: "checkmark",
            tone: .success,
            duration: 1.4,
            accessibilityIdentifier: "dictation-copy-toast"
        )
    }

    public static func dictationDeleted(id: UUID = UUID()) -> Toast {
        Toast(
            id: id,
            title: "Dictation deleted",
            hint: "(⌘Z to undo)",
            systemImage: "trash",
            tone: .neutral,
            duration: 5,
            accessibilityIdentifier: "dictation-delete-toast",
            undoActionName: UndoActionName.deleteDictation
        )
    }
}

public enum UndoActionName {
    public static let deleteDictation = "Delete Dictation"
}

public enum ToastStack {
    public static let maximumVisible = 3

    public static func visible(_ toasts: [Toast]) -> [Toast] {
        Array(toasts.suffix(maximumVisible))
    }

    public static func posting(_ toast: Toast, onto toasts: [Toast]) -> [Toast] {
        var remaining = toasts
        if let name = toast.undoActionName {
            remaining.removeAll { $0.undoActionName == name }
        }
        return remaining + [toast]
    }
}
