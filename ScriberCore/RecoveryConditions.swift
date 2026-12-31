import Foundation

public enum RecoveryConditionKind: Hashable, Sendable {
    case setupUnfinished
    case permissions
    case apiKey
    case usage
}

public struct RecoveryCondition: Identifiable, Equatable, Sendable {
    public let kind: RecoveryConditionKind
    public let title: String
    public let message: String
    public let actionTitle: String
    public let accessibilityIdentifier: String

    public var id: RecoveryConditionKind { kind }

    public init(
        kind: RecoveryConditionKind,
        title: String,
        message: String,
        actionTitle: String,
        accessibilityIdentifier: String
    ) {
        self.kind = kind
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.accessibilityIdentifier = accessibilityIdentifier
    }
}

public enum RecoveryConditions {
    /// Returns all unresolved conditions, worst first (the pill shows only one).
    /// Measured: `.setupUnfinished` is only reachable via See History after canceling a setup test dictation.
    public static func current(
        onboardingDismissed: Bool,
        servicesEnabled: Bool,
        permission: PermissionReadiness,
        credential: CredentialReadiness,
        creditsResetAt: Date? = nil
    ) -> [RecoveryCondition] {
        guard onboardingDismissed else {
            return [
                RecoveryCondition(
                    kind: .setupUnfinished,
                    title: "Setup is not finished",
                    message: servicesEnabled
                        ? "Your shortcut works already. Setup has a quick test and two options left."
                        : "Scriber cannot dictate until setup is done. It takes a minute.",
                    actionTitle: "Finish Setup",
                    accessibilityIdentifier: "setup-unfinished-banner"
                )
            ]
        }
        var conditions: [RecoveryCondition] = []

        if !permission.isReady {
            conditions.append(
                RecoveryCondition(
                    kind: .permissions,
                    title: "Dictation is unavailable",
                    message: permission.recoveryMessage,
                    actionTitle: "Review Permissions",
                    accessibilityIdentifier: "permission-recovery-banner"
                )
            )
        }

        if !credential.isReady {
            conditions.append(
                RecoveryCondition(
                    kind: credential.resolvesInUsageSettings ? .usage : .apiKey,
                    title: credential.title,
                    message: credential.recoveryMessage(creditsResetAt: creditsResetAt),
                    actionTitle: credential.resolvesInUsageSettings ? "View Credits" : "Update Key",
                    accessibilityIdentifier: "credential-recovery-banner"
                )
            )
        }

        return conditions
    }
}
