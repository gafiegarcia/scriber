import SwiftUI

/// Settings is a separate window so every workspace stays searchable and keeps
/// SwiftUI's toolbar search item unconditional.
enum Workspace: Hashable, CaseIterable, Identifiable {
    case dictation

    var id: Self { self }

    var title: String {
        switch self {
        case .dictation: "Dictation"
        }
    }

    var searchPrompt: String {
        switch self {
        case .dictation: "Search Dictations"
        }
    }
}
