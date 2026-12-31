#if DEBUG
import Foundation
import SwiftData

/// Deterministic history for `--ui-testing-seed-history` (23 records, 22 rendered — entry 06 is in-flight).
/// Namespaces audio as `ui-testing-fixture-*.m4a` because `PendingAudio` is shared under `--ui-testing`.
/// Keeps all dates within 30 days, fixed wall times for Today, and valid app-produced field combinations.
@MainActor
enum UITestingHistoryFixture {
    private static let entries: [Entry] = [
        Entry(
            index: 1, dayOffset: 0, hour: 18, minute: 42, duration: 47.6,
            text: """
                So the plan for the Tokopedia batch is three hero angles per SKU, \
                then the macro pass on the texture and the seams, and I want the \
                turntable shot last because that is the one that eats the most \
                time and I would rather lose it than lose a hero. Lighting stays \
                where it is from this morning, the big softbox camera left and the \
                strip as a rim on the right, but I need to flag the background \
                because it is picking up a green cast from the wall. If the client \
                comes back asking for lifestyle frames as well, that is a second \
                day and it should be quoted as one rather than squeezed into this.
                """,
            state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 2, dayOffset: 0, hour: 17, minute: 15, duration: 3.4,
            text: "Remember to charge both camera batteries before the shoot tomorrow.",
            state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 3, dayOffset: 0, hour: 16, minute: 3, duration: 12.8,
            errorMessage: "ElevenLabs is unavailable",
            state: .failed, audioFileName: "ui-testing-fixture-service-unavailable.m4a"
        ),
        Entry(
            index: 4, dayOffset: 0, hour: 15, minute: 58, duration: 8.1,
            errorMessage: "The retained recording is no longer available.",
            state: .failed
        ),
        Entry(
            index: 5, dayOffset: 0, hour: 14, minute: 21, duration: 5.9,
            errorMessage: "Canceled before transcription.",
            state: .canceled, audioFileName: "ui-testing-fixture-canceled.m4a"
        ),
        // Must stay filtered out while transcribing.
        Entry(
            index: 6, dayOffset: 0, hour: 13, minute: 12, duration: 2.2,
            state: .transcribing, audioFileName: "ui-testing-fixture-in-flight.m4a"
        ),
        Entry(
            index: 7, dayOffset: 0, hour: 11, minute: 7, duration: 6.3,
            text: "Ask Rina whether the seamless white cyc is free on Thursday afternoon.",
            errorMessage: "No editable text box was focused.",
            state: .succeeded, delivery: .copied
        ),
        Entry(
            index: 8, dayOffset: 0, hour: 9, minute: 35, duration: 14.2,
            text: """
                Two lines' worth: the invoice for last month's product batch still \
                has not gone out, and I should send it before the end of the week.
                """,
            state: .succeeded, delivery: .pasted
        ),

        Entry(
            index: 9, dayOffset: 1, hour: 21, minute: 4, duration: 18.7,
            text: """
                Finished the array methods section tonight. Map and filter make \
                sense now, reduce still does not, so tomorrow is reduce and \
                nothing else until it sticks.
                """,
            state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 10, dayOffset: 1, hour: 19, minute: 47, duration: 2.8,
            text: "Order more gaffer tape.",
            state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 11, dayOffset: 1, hour: 18, minute: 30, duration: 22.4,
            text: """
                Client feedback, verbatim: "the third angle feels flat — can we get \
                more separation from the background?" Which means the rim light is \
                too soft and too close. Move it back a meter and drop the diffusion \
                to a single layer, then reshoot only that angle.
                """,
            errorMessage: "No text box was focused to paste into.",
            state: .succeeded, delivery: .copied
        ),
        Entry(
            index: 12, dayOffset: 1, hour: 16, minute: 52, duration: 31.5,
            errorMessage: "The request timed out.",
            state: .failed, audioFileName: "ui-testing-fixture-timeout.m4a"
        ),
        Entry(
            index: 13, dayOffset: 1, hour: 13, minute: 19, duration: 7.1,
            text: "Necesito revisar la iluminación antes de la próxima sesión.",
            languageCode: "es", state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 14, dayOffset: 1, hour: 8, minute: 58, duration: 4.5,
            text: "Coffee, then the storyboard for the Shopee spot.",
            state: .succeeded, delivery: .pasted
        ),

        Entry(
            index: 15, dayOffset: 3, hour: 20, minute: 11, duration: 16.9,
            text: """
                The b-roll checklist is worth writing down properly: hero, macro, \
                texture, turntable, in-hand, and one wide with the packaging.
                """,
            state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 16, dayOffset: 3, hour: 17, minute: 26, duration: 1.8,
            errorMessage: "The retained recording is no longer available.",
            state: .canceled
        ),
        Entry(
            index: 17, dayOffset: 3, hour: 15, minute: 4, duration: 38.2,
            text: """
                Note to self about the freeCodeCamp project: the reason the counter \
                kept resetting was that I was declaring the variable inside the \
                loop, so every pass built a new one and threw the old value away. \
                Moving it above the loop fixed it in one line. The lesson is less \
                about the syntax and more about noticing when something resets \
                exactly as often as the block runs, because that is the tell.
                """,
            state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 18, dayOffset: 3, hour: 12, minute: 38, duration: 5.2,
            text: "Back up yesterday's cards to the working drive and the archive.",
            errorMessage: "No editable text box was focused.",
            state: .succeeded, delivery: .copied
        ),
        Entry(
            index: 19, dayOffset: 3, hour: 9, minute: 12, duration: 3.7,
            text: "Ask about the lens rental for next week.",
            state: .succeeded, delivery: .pasted
        ),

        Entry(
            index: 20, dayOffset: 6, hour: 22, minute: 40, duration: 11.4,
            text: """
                Shot list came in under time today, which never happens. Write down \
                why while it is fresh: everything was pre-lit before the product \
                arrived.
                """,
            state: .succeeded, delivery: .pasted
        ),
        Entry(
            index: 21, dayOffset: 6, hour: 16, minute: 15, duration: 9.6,
            errorMessage: "ElevenLabs rejected this API key. Check that it is correct and enabled.",
            state: .failed, audioFileName: "ui-testing-fixture-authentication.m4a"
        ),
        Entry(
            index: 22, dayOffset: 6, hour: 11, minute: 48, duration: 4.1,
            text: "Follow up on the invoice from the Studio Delapan batch.",
            errorMessage: "No editable text box was focused.",
            state: .succeeded, delivery: .copied
        ),
        Entry(
            index: 23, dayOffset: 6, hour: 8, minute: 5, duration: 2.1,
            text: "Buy oat milk.",
            state: .succeeded, delivery: .pasted
        )
    ]

    /// Saves explicitly so rows are visible to `@Query`'s first fetch.
    static func seed(into context: ModelContext) {
        let calendar = Calendar.autoupdatingCurrent
        for entry in entries {
            context.insert(entry.makeRecord(calendar: calendar))
        }
        try? context.save()
    }

    private struct Entry {
        let index: Int
        let dayOffset: Int
        let hour: Int
        let minute: Int
        let duration: Double
        var text: String?
        var errorMessage: String?
        var languageCode: String?
        let state: TranscriptionState
        var delivery: DeliveryState = .notAttempted
        var audioFileName: String?

        init(
            index: Int,
            dayOffset: Int,
            hour: Int,
            minute: Int,
            duration: Double,
            text: String? = nil,
            errorMessage: String? = nil,
            languageCode: String? = nil,
            state: TranscriptionState,
            delivery: DeliveryState = .notAttempted,
            audioFileName: String? = nil
        ) {
            self.index = index
            self.dayOffset = dayOffset
            self.hour = hour
            self.minute = minute
            self.duration = duration
            self.text = text
            self.errorMessage = errorMessage
            self.languageCode = languageCode
            self.state = state
            self.delivery = delivery
            self.audioFileName = audioFileName
        }

        func makeRecord(calendar: Calendar) -> DictationRecord {
            DictationRecord(
                id: UITestingHistoryFixture.id(index),
                createdAt: UITestingHistoryFixture.date(
                    dayOffset: dayOffset,
                    hour: hour,
                    minute: minute,
                    calendar: calendar
                ),
                durationSeconds: duration,
                text: text,
                detectedLanguageCode: languageCode ?? (text == nil ? nil : "en"),
                transcriptionState: state,
                deliveryState: delivery,
                errorMessage: errorMessage,
                pendingAudioRelativePath: audioFileName
            )
        }
    }

    // Force-unwrapped so a broken format string fails loudly instead of losing determinism.
    private nonisolated static func id(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "D1C7A7E0-0000-4000-8000-%012X", index))!
    }

    // Caller passes Calendar.autoupdatingCurrent to match DictationHistoryView grouping.
    private nonisolated static func date(
        dayOffset: Int,
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> Date {
        let today = calendar.startOfDay(for: .now)
        let day = calendar.date(byAdding: .day, value: -dayOffset, to: today) ?? today
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }
}
#endif
