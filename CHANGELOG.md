# Changelog

This file records intentionally identified Scriber releases and prerelease snapshots. Ordinary development builds belong in Git history, not here.

## Unreleased

### Fixed

- **The Window menu stays intact while dictating.** Starting a dictation or changing app state with the Window menu open used to drop AppKit's window items (such as Close, Fill, and Center) because SwiftUI rebuilt the main menu on every coordinator update. App state now tracks per-property with Observation, and dictation history updates stay isolated from the main window's toolbar and commands.

## 0.12.0 (build 417) — 2026-12-31

Groq joins ElevenLabs as a second transcription provider, running OpenAI's Whisper with a Zero Data Retention option. Permission labels and checks now follow macOS 27 and 27.3 — including **System & App Protection Override**, partial per-app access detection, and an **Allow** button that opens System Settings directly.

### Added

- **Dictate through Groq.** Scriber can now send your dictations to Groq, which runs OpenAI's Whisper, as well as to ElevenLabs. Setup asks which one you want, and describes both: ElevenLabs is the more accurate of the two and removes filler words, but trains on your recordings unless you switch that off; Whisper on Groq is slightly less accurate, never trains on your recordings, and can be set to keep none of them. Groq offers two models — **Whisper Large v3**, the more accurate, and **Whisper Large v3 Turbo**, faster and cheaper. Add a key for each under the new **Providers** tab in Settings, and switch between them with **Provider** on the Dictation tab. Keyterms, filler-word removal and the credits row stay ElevenLabs-only.
- **Turning off Groq's data retention.** Choosing Groq in setup walks you to Groq's **Zero Data Retention** switch, and the Providers tab links to it.

### Changed

- **Settings' ElevenLabs tab is now Providers**, holding both keys.
- **Permission labels follow macOS 27 and 27.3, and detect partial access.** Scriber now matches System Settings on every supported macOS: **System & App Protection Override** on macOS 27.3+, **Device Control and Data Access** on 27.0–27.2, and **Accessibility** on 26. On macOS 27.3+, Scriber checks for whole-Mac access rather than treating per-app access as ready — showing an amber **partial access** warning if only specific apps were allowed — adds a short inline setup hint for the **+ → Recently Requested → Override System Protections** flow, and opens System Settings directly when you press **Allow**. Permission buttons now use a concise **Open Settings** label so long macOS 27 pane names never truncate.
- **New titles for setup's privacy step:** "Your voice, not their training data" with ElevenLabs, "Tell Groq to forget everything" with Groq.

## 0.11.0 (build 410) — 2026-12-15

A redesigned menu bar menu, with your recent dictations, your ElevenLabs credits and a way to start dictating without the shortcut. Updates you ask for now show their progress in the pill. Long dictations no longer time out while uploading, and recordings are half the size.

### Added

- **A redesigned menu bar menu.** It opens with Scriber's name and version, and clicking that row opens the app. **Start Dictation** starts a hands-free dictation without the shortcut, which it shows beside it. **Recent Dictations** lists your last five transcripts; choose one to copy it, and a brief **Copied** confirms it. **ElevenLabs credits** shows how much you have left, and **Check for Updates…** and **Settings…** sit at the bottom. The two grey lines about holding and tapping the shortcut are gone.
- **See what changed after an update.** For a day or so after Scriber updates, the menu bar menu reads **Updated to vX**; click it for the release notes, and it goes away.
- **Check for Updates…** is also in the Scriber menu, below **About Scriber**.
- **Updates you ask for show their progress.** Choosing **Check for Updates…** or **Update to vX** shows Scriber's pill at the bottom of the screen: checking, then whether you are up to date, and if not, **What's New** and **Download**, then **Relaunch Now** once it is ready. Press Escape to hide it at any point; it comes back when there is something new to say. While Scriber is checking or downloading, the dictation shortcut waits — pressing it shows you why — and an update never interrupts a dictation or the notice after one. Updates Scriber installs by itself stay as quiet as before.

### Changed

- **Recordings are half the size.** Scriber was meant to record at 64 kbps but had been saving at about 128 kbps, so every dictation uploaded twice the data it needed to. It now records at 64 kbps.
- **An update leaves your windows as they were.** When Scriber updates and restarts, it now brings back exactly the windows you had open — the main window, Settings, both or neither — whether it updated by itself at the lock screen or because you chose **Update** or **Install**. They return behind whatever you are working in, and the app you were typing in keeps the keyboard. Before, choosing **Update** always brought the main window back, even if you had closed it. This takes effect from the update after this one, since it is the version being replaced that notes which windows were open.
- **Install Now** in Settings → General is now **Relaunch Now**.

### Fixed

- **Long dictations no longer time out while uploading.** A dictation of a few minutes could take half a minute or more to upload, then fail with **Connection timed out** even though ElevenLabs had transcribed it and charged for it. Recordings now upload over a connection that does not slow down this way, opened while you are still talking. If a dictation longer than a minute does time out, Scriber no longer sends it again by itself, since each repeat is charged in full; retry it from **Dictation history** when you choose.

## 0.10.1 (build 404) — 2026-11-12

The first update Scriber installs by itself. Dictations now go to ElevenLabs' Scribe v3, which makes fewer word errors at the same price, and an update no longer leaves Scriber's window open behind the lock screen.

### Changed

- **Dictations are transcribed by Scribe v3.** ElevenLabs' newest model makes fewer word errors than Scribe v2, at the same price per hour. **Remove filler words and false starts** still does more than its name says: besides dropping fillers, it tidies casual speech toward written form, so switch it off if you want your words kept as you said them.
- **Keyterms stop at 100.** Past 100, ElevenLabs bills every dictation as at least 20 seconds long, so a short one would cost several times what it should. A list you saved before this keeps working.
- **A keyterm can be 50 characters long.** Scriber used to refuse one of exactly 50, which ElevenLabs accepts.

### Fixed

- **Updating no longer opens Scriber's window.** When Scriber installed an update at the lock screen and restarted itself, it came back with its main window open, waiting for you when you unlocked. It now comes back quietly, the way it does when your Mac starts up: menu bar and shortcut only. Settings → General still says **Updated to vX today** if you want to know.

## 0.10.0 (build 402) — 2026-11-11

The last update you install by hand. From here on Scriber updates itself: it fetches each new version quietly and installs it the next time your Mac locks or you quit Scriber, with nothing to download, drag or confirm. If you would rather be asked first, switch **Automatically update** off in Settings → General.

### Added

- **Scriber now installs its own updates.** It still checks GitHub once a day, but instead of pointing you at a download page it fetches the new version quietly and installs it the next time your Mac locks or you quit Scriber. Your Mac being locked is when you cannot dictate anyway, so the few seconds it takes to restart go unnoticed. If Scriber was force-quit or crashed with an update waiting, the update installs the next time Scriber opens. Nothing pops up afterwards; Settings → General says **Updated to vX today**, with **What's New** linking to the release notes. Every update is checked against Scriber's own signature before it installs.
- **Automatically update**, in Settings → General, replaces **Check for updates automatically**. Switched off, Scriber still checks daily but asks first: Settings shows **vX is available** with **What's New** and **Install**, and the menu bar menu offers **Update to vX**. Either one downloads, installs and relaunches in one go. If you had switched the old setting off, the new one starts off too. An update never installs while a dictation is still recording, transcribing or pasting.

### Changed

- **Homebrew installs update like every other.** Scriber no longer tells Homebrew users to run `brew upgrade`; it updates itself, and Homebrew keeps listing it.

### Removed

- **The Homebrew update dialog in Settings**, and the release-page link that **Get vX** opened. Updates install from inside Scriber now.

## 0.9.7 (build 400) — 2026-10-29

### Added

- **Read a long dictation in full without copying it.** Dictation history shows up to four lines of each transcript, and the only way to read the rest of a longer one was to copy it out. An entry that is cut off now offers **See more** beneath its text, which opens the whole transcript where it is, and **See less** to fold it back. It appears only on entries that are actually cut off at the window's current width, so narrowing the window can add it to a few more. Entries you open stay open until you close the window.
- **The last minute of a dictation counts down in amber.** When a recording is a minute from the 20-minute limit, the pill's timer switches to the time left — 0:59 down to 0:00 — on an amber badge, so a long dictation is not cut off without warning. The badge stays readable whatever app is behind the pill, in light and dark mode alike. It makes no sound, because the microphone is still listening.
- **Deleting a dictation now tells you how to get it back.** Deleting an entry from **Dictation history** shows a toast reading **Dictation deleted (⌘Z to undo)**. Deleting several in a row shows just one, and pressing ⌘Z puts the entry back and clears the toast.

### Changed

- **Toasts appear where they sit instead of sliding in from the right.** The main window's toasts now form out of the glass in place, the way Liquid Glass controls elsewhere in macOS do, and fade away the same way, while the ones above make room. With Reduce Motion on they simply fade. Copying several transcripts in quick succession no longer makes the stack stutter, since copying from **Dictation history** no longer writes to your history at all.
- **A dictation can now run for 20 minutes instead of 10.** The limit is only there to stop a hands-free dictation you forgot about from spending your credits, and at ten minutes it was cutting off people who were simply talking. Longer recordings also get proportionally longer to transcribe, so a long dictation is not set up to fail at the last step.
- **The pill appears on the screen your pointer is on.** With more than one display, the pill used to go to the screen holding the app you were typing in. It now goes where your pointer is, which is usually where you are looking, while your words still go to the text cursor wherever it is. Finding that screen also no longer asks macOS for a list of every window, which could add a noticeable pause before the pill appeared.
- **A long dictation history no longer slows Scriber's launch or the main window.** Each launch, and each time the main window opens, Scriber tidies up dictations that failed or were canceled. It used to read your entire history to find them, so the longer you used Scriber the longer that took. It now reads only the dictations that could need tidying, so the time no longer grows with your history.
- **A dictation stopped by the 20-minute limit is no longer pasted.** If it ran that long you may well have walked away, and pasting 20 minutes of words into whatever happens to have the cursor could land them anywhere. Scriber now transcribes it, saves it to **Dictation history**, and copies it to the clipboard instead, sounding your alert once when it stops. The notice reads **Stopped at 20 minutes**, stays on screen until you dismiss it, and offers **See History**. If the transcription fails, you're offline, or your credits have run out, you get the usual notice and its usual button, with the same heading.

### Fixed

- **The shortcut no longer starts a dictation on the lock screen.** With a shortcut made only of modifier keys, such as **Right ⌥**, pressing it while your Mac was locked started recording, and **Escape** could not stop it: the lock screen keeps every other key to itself, so Escape turned the display off instead. Scriber now ignores the shortcut until you unlock, and locking your Mac mid-dictation cancels it the way Escape does, so it waits in **Dictation history** like any other canceled dictation.
- **Your audio no longer comes back garbled after dictating into a Bluetooth headset.** With **Mute other audio while dictating** on and AirPods or another Bluetooth headset as your microphone — chosen in Settings, or picked up by System Default — your music returned while the headset was still switching out of call mode, so you heard about a second of mangled sound at a volume you could not change. Scriber now keeps other audio muted for about two seconds after a Bluetooth dictation, long enough for the headset to settle. Built-in and wired microphones are unchanged. If a dictation fails inside that window — you're offline, say — its alert sound plays as your audio comes back instead of being muted along with it.
- **Allow for Accessibility now brings Scriber back into the list.** If you had removed Scriber from **Privacy & Security → Device Control and Data Access** (called **Accessibility** before macOS 27), Allow opened that page with Scriber missing from it until you quit and reopened the app. Allow now shows macOS's own prompt, which puts Scriber back in the list, and its **Open System Settings** button takes you straight there.
- **The Transcribing pill's spinner no longer flashes black.** When the pill came back after being dismissed — retrying a dictation from History, or recovering a canceled one — its spinner drew with black spokes for a few frames before turning grey. It is now a new spinner that stays grey from the moment it appears, and every other spinner in Scriber — in Settings, in setup, and on a History row being retried — is the same one.
- **Turning off Scriber's microphone access now takes effect while Scriber is running.** If you switched Scriber off under **Privacy & Security → Microphone** and chose **Later** when macOS offered to quit it, Scriber kept acting as if it could hear you: dictations started, recorded silence, and ended with **No sound from the microphone**. Scriber now shows its permission warning within a few seconds and refuses to start a dictation, and switching access back on works again without a relaunch.
- **Reopening the main window no longer pushes Dictation against the window buttons.** After you closed and reopened the window, **Dictation** and its count sat too far left, touching the close, minimize, and zoom buttons until you typed, resized, or switched apps. They now open where they belong.

## 0.9.6 (build 369) — 2026-09-21

An input and credits release. A microphone whose input volume sits at zero used to hand Scriber a few seconds of perfectly good audio and then silently lose the rest of a long dictation; Scriber now reads the volume macOS actually holds and answers with **Input volume is zero** at the moment you press the shortcut, and setup can no longer be finished with a dead microphone. Running out of ElevenLabs credits no longer locks you out of dictating or reports your API key as invalid — the recording is made, saved to **Dictation history**, and waiting there to retry. The pill also stops crossfading its words, which was flashing a dismissed notice's text underneath it.

### Added

- **Scriber now stops a dictation when your input volume is zero, and tells you at the moment you press the shortcut.** With that slider at the far left, macOS hands Scriber several seconds of perfectly good audio before the input goes dead — because it does not apply a zero input volume while your Mac's built-in audio is awake, and Scriber's own start cue wakes it. So a long dictation would begin normally, transcribe its first few seconds, and silently lose everything after that: the level meter looked healthy, nothing warned you, and the words were gone. Scriber now reads the volume macOS actually holds for your microphone, which tells the truth from the first instant, and answers with **Input volume is zero** and **Check Input** instead of recording into nothing. The reading happens beside the dictation and never delays the pill, and it never interrupts a dictation you have already finished — if one did capture something usable, you keep it. Only an exact zero stops anything: a very quiet setting still works, and a microphone whose volume macOS does not publish at all is left alone rather than refused.
- **Setup can no longer be completed with a dead microphone.** Its test passed as soon as anything crossed the hearing threshold — and at zero input volume a single system alert sound through your speakers is enough, because that sound wakes the audio unit and the microphone hears it. You could arrive at that step, press Return a moment too early, and be told **Scriber can hear you** with **Continue** lit, without having said a word. Setup now knows the volume is zero, says so in place of the generic advice, and does not open the microphone at all until the volume is fixed — at which point the meter starts on its own, with nothing to press. Settings' **Check Input Level** behaves the same way and shows the same warning.

### Changed

- **Settings' Sound tab keeps Open Sound Settings visible.** It used to appear only once **Check Input Level** was running, so the one button that reaches the place where input volume actually lives was hidden behind starting a test. Both controls now sit together, and starting the test changes the first button to **Stop** rather than moving anything.
- **Setup's microphone help no longer asks whether you are hearing anything.** It read as a question about your speakers on a step about your microphone, and it was put to everyone, including people with nothing wrong. It now asks about the thing on screen — **Bar staying flat?** — and its advice says what to aim for: halfway along the slider is recommended.
- **Running out of ElevenLabs credits no longer stops you dictating.** Scriber used to refuse the dictation before the microphone opened, which meant that once your credits ran out you were locked out until something happened to make Scriber re-check your account — and nothing does that on a clock, so the morning your credits reset, Scriber could still be telling you they hadn't. It now behaves the way it already does when you are offline: it records, it tries, and if ElevenLabs refuses, the dictation is saved in **Dictation history** with its recording, ready to **Retry** once you have credits again. Being out of credits is now something Scriber tells you rather than something it holds you to — the menu bar shows it, the main window shows it, and a notice appears when a dictation is actually refused. Where ElevenLabs tells Scriber when your credits reset, all three now say so: "Resets in 3 hours" under the menu bar warning, and the same in the notice and the window. Once that reset time has passed, the warning stops claiming anything on its own.
- **The notice you get when credits run out is a taller one that tells you where your words went.** It reads "No ElevenLabs credits left", says your dictation is saved in History and ready to retry, and offers **See History** beside **View Credits** — the first because knowing a long thought was not lost is the urgent part, the second because that is where credits are bought. A dictation refused for credits is the only thing that raises it; Scriber no longer greets you with it at launch, since it does not stop you doing anything.
- **The credits card's two buttons are both called Refresh.** One of them said "Retry Credit Usage" for the same action.
- **The recording timer now counts the audio Scriber actually has, rather than the time since it asked for the microphone.** Opening the microphone normally takes a few hundredths of a second, but occasionally macOS takes far longer to hand over the first audio — twice in three days, measured at about 1.9 seconds each time — and anything said in that gap is not recorded at all. The timer used to start when the microphone was asked for, so it counted those seconds as if they were yours and the wait looked like a dictation that was working. It now starts at the first audio that arrives: the pill sits at 0:00 with a flat meter until Scriber can genuinely hear you. The wait itself is unchanged and still costs you those words — Scriber now shows that instead of hiding it.

- **The pill no longer crossfades between what it says.** Its words and symbol are replaced at once, the way its size already was. The fade was never deliberate — it came from a modifier meant only for the recording pill's Cancel and Confirm controls, which unavoidably animated everything else in the row alongside them. It also produced a visible fault: after dismissing a **Recover canceled dictation?** notice with `Escape`, the ✕ or **See History**, retrying that recording from History flashed the word **Ready** below the pill for a fraction of a second before **Transcribing…** arrived. That was the dismissed notice's own words fading out, drawn at the size the notice used to be. The spinner is fixed by the same change: it used to look blackened as it arrived, which was it fading up from nothing over the pill's glass. Cancel and Confirm still arrive and leave smoothly during a recording, with the timer and meter making room for them — that is now the only thing in the pill that animates, and the timer itself is replaced rather than crossfaded, so a second ticking over as you move the pointer onto the pill can no longer draw two times at once.

- **The "No words detected" notice you get after retrying from History is narrower, and closes with `Escape` or on its own rather than with a ✕.** Every other short notice — recording, transcribing, "Copied", "Canceled" — is the same width, so moving between them only changes the words. This one was 66 points wider, which made the capsule jump the instant **Transcribing…** became **No words detected**, while the words themselves were still crossfading. Dropping the ✕ takes it most of the way back: the notice is 230 points rather than 270, so there are 26 points of change instead of 66. It goes on its own after five seconds as it always has, pausing while your pointer is on it, and `Escape` still closes it now. Nothing was lost by removing the ✕ that the notice offered to do — it offers no recovery, because the input it would send you to is not what went wrong.

- **The "No words detected" pill has lost its second line and is 96 points narrower.** It read *"No recognizable words in the recording"* under **No words detected**, which is the title again in longer words. The title and the **Check Input** button beside it already say what happened and what to do about it, so the caption is gone and the pill is a one-liner at 364 points rather than a two-line 460. **No sound from the microphone** keeps its caption: no sound arriving is a different problem from sound arriving with nothing in it, and that pill's caption says which.

### Fixed

- **The microphone level meter no longer freezes when the level holds steady.** It advanced only when the number it was given changed, so an input sitting at a constant level — a muted microphone, or an input volume dragged to zero — stopped it scrolling entirely: the bars held whatever they last showed while the meter carried on being fed. It was plainest in **Check Input Level** and in setup, where the frozen bars still held real audio. The recording pill had it too and never showed it, because by then every bar is flat and a stopped meter looks exactly like a running one.
- **Setup and Settings now agree on how a microphone Scriber cannot open looks.** The same warning, from the same check, was drawn in red during setup and in orange on Settings' Sound tab. It is orange in both now: an input that will not open is something to go and fix, not something that has already failed.
- **The ElevenLabs tab no longer keeps saying a key is verified after it has stopped verifying.** The green "API key verified with ElevenLabs and saved in your Mac login Keychain." is drawn in place of the key's status, not beside it, so if the key's standing changed while the window was open — a dictation refused, a re-check — the tab went on showing the confirmation from when you saved it, and only told you the truth once you closed Settings and opened it again. The confirmation now steps aside as soon as the key stops verifying.
- **The Credits section names your plan rather than printing ElevenLabs' code for it.** The name came straight from the API, which writes it as an identifier — so anyone above the free tiers read "Growing_business plan", and the two grant tiers came out as "Grant_tier_1_2025_07_23 plan". Underscores are now spaces, and where the tier's name carries the date it was introduced, that date is dropped: it dates the plan rather than naming it. **Free plan** was always spelled correctly, which is why this went unseen.
- **Running out of ElevenLabs credits no longer reports your API key as invalid.** ElevenLabs answers a request it has no credit for with the same status code it uses for a rejected key, and says which it is only in the reply's text — so the first dictation after the credits ran out failed with "ElevenLabs rejected this API key", Settings showed the key as **Invalid** in red, and every later dictation was refused for a key that was working perfectly. Scriber now reads the reply, shows **No ElevenLabs credits left** with **View Credits**, and leaves the key alone. Two things back this up: a refused dictation no longer marks a key invalid by itself — Scriber re-checks the key against ElevenLabs first, which costs no credit — and the ElevenLabs tab in Settings re-checks whenever you open it, so a verdict left over from earlier corrects itself instead of waiting for you to retype a key that was never the problem.

## 0.9.5 (build 352) — 2026-09-17

A setup and notices release. Setup no longer counts itself finished two steps early, no longer opens behind the window you cannot use, and no longer starts a dictation while you are testing the shortcut. The pills were measured against what they actually hold rather than cut off mid-sentence, and deleting a dictation is one click with `⌘Z` behind it instead of four clicks and a dialog.

### Added

- **The transcribing pill has a Cancel button.** Canceling mid-transcription was previously possible only with `Escape`. It sits exactly where the recording pill's Cancel was, so nothing shifts as a recording becomes a transcription, and it does what the key does.

### Changed

- **Deleting a dictation is one click, and `⌘Z` brings it back.** Delete used to sit behind the `···` menu and then a confirmation dialog — four clicks to remove one entry, on something you do every day, which read as obstruction rather than safety. Delete is now its own button beside Copy, it acts immediately, and the way back is the one every Mac app already has: **Edit ▸ Undo** or `⌘Z` restores the entry, its transcript, and any recording it was keeping for retry. Press it again and the one before that comes back; `⇧⌘Z` deletes it again. The `···` menu is gone — Delete was the only thing in it. Right-clicking a row still offers Copy, Retry and Delete, and none of them asks first now. Delete is unavailable on an entry while it is retrying, since its recording is in use. **Clear Dictation History still asks**, because wiping everything is not something you reach by mis-aiming — and clearing everything cannot itself be undone, though an entry you deleted beforehand keeps its own `⌘Z`.
- **The countdown ring now sits beside the close button on every notice.** On the one-line notices — **Permissions required**, the ElevenLabs credential ones, **Transcription failed**, **No words detected**, **No sound from the microphone** — it used to sit to the left of the buttons, so the thing counting down was separated from the ✕ it was counting down to. The taller notices already had it beside the ✕; now all of them do.
- **Delete is red, the way Copy is blue.** The color is there at rest rather than arriving on hover, so you can see which of the two you are about to hit before the pointer is on it. Pointing at either still lifts the same faint gray square behind it. A Copy button with nothing to copy stays dim and does not react at all.
- **The short pills are 76 points narrower and the recording one no longer says the word "Recording".** They were 280 points wide; they are now 204. The recording pill shows the elapsed time and the level meter — a red meter running beside a stopwatch in Scriber's own pill did not need the label — and the meter now takes whatever width Cancel and Confirm are not using rather than being a fixed 58 points: it roughly doubles, to 118, while the pointer is away, and narrows to 44 in hands-free where both controls share the row with it. Cancel and Confirm sit on the pill's curve rather than slightly inside it. VoiceOver is still told it is a recording, and reads the elapsed time when you ask for it rather than announcing it every second.
- **A dictation that fails before it is saved now tells you what went wrong, and stops offering buttons that did nothing.** When the microphone would not open, the recording would not finish, or the entry itself would not save, Scriber showed **Transcription failed** with **Retry** and **See History** — but no history entry existed, so Retry did nothing at all and See History had nothing to show. Those failures now read **Dictation failed** in a box rather than a one-line pill, carry no buttons, and print the whole of what went wrong instead of one truncated line, selectable so you can copy it into a bug report. Where the words are macOS's, you now get all of them: it answers a recording it cannot start with just "Cannot Record" and leaves the explanation in a second sentence, which Scriber was throwing away. Where the words were Scriber's, they no longer read like a debugger — "No recording is active." and "The microphone recording did not finish." are now "The recording ended before it could be saved." and "The recording did not finish saving." **Transcription failed** is unchanged and still offers both buttons; those failures do have an entry waiting, and it holds the full message.
- **The copied-result box is 50 points narrower**, at 430, and the transcript inside it sits a little further below the line above. It shares its width with the new failure box: the two appear in the same place minutes apart, and at different widths the second read as the pill having moved rather than as a different notice.
- **Clicking a pill's surface no longer does anything.** Seven pills used to act on a click landed anywhere on the glass, away from any button — opening the main window, a Settings tab, or macOS Sound settings, or dismissing themselves. Nothing said they would. The pill floats over whatever you are working in, where a click aimed past it is easy to make, so it now acts only through the buttons you can see, `Escape`, and the dictation shortcut.
- **A day's name in your history carries a little space above and below it.** Today, Yesterday, and every other day label used to sit flush against the rows on both sides; each now has 6 points of room.
- **Scriber's spelling is American throughout.** The app read British in places — "Cancelled", "No recognisable words" — against a Mac whose own interface is American, and it had started disagreeing with itself: the pill offered to recover a "canceled" dictation while History labeled that same dictation "Cancelled". Entries already in your history keep the wording they were saved with.
- **Every dictation sound but the start and cancel cues is now your own alert sound.** Scriber played your alert sound for failures but a hard-coded Tink for a cancellation or a transcript that landed on the clipboard. Tink is the macOS default, so on most Macs the two were the same sound at two different volumes — but if you had chosen a different alert sound, Scriber played Tink at you anyway, which is very often the exact sound you had chosen away from. A transcript landing on the clipboard, a failure, no signal and no words now all play whichever alert sound you have set, and silencing the system alert silences them. **Canceling keeps Tink**, because it is the one ending that happens while **Mute other audio while dictating** is still holding the rest of your Mac quiet — and that mute silences anything Scriber does not play itself, so a cancellation asking macOS for your alert sound was heard as nothing at all. Scriber will have cues of its own here in a later version.
- **The sounds Scriber plays itself are louder.** The start and cancel cues sat at just over half volume, which put them well under the system alert sound the other endings use — on a Mac where both are Tink, the same sound arrived at two noticeably different levels. They are closer now. The alert sound is still governed by **Alert volume** in System Settings → Sound, which is yours to set and which Scriber does not touch.

### Fixed

- **Coming back to Scriber mid-setup brings back setup, and nothing else.** If you closed the setup window before finishing and then reopened the app — from the Dock, or by launching it again — Scriber opened the main window, which then reopened setup *behind* it. You arrived at a window you cannot really use, with the one you needed hidden under it. Reopening now asks the same question a launch does and gives you setup on its own until it is finished.
- **Quitting during setup no longer skips the rest of it.** Setup used to count itself finished the moment you reached **Try it** — two steps early, because that is where the shortcut has to start working — so quitting there and reopening Scriber gave you the main window and never showed setup again. You never saw the last step, or the two options on it. Setup is now over when you say it is, by **Done** or by **Skip Setup**, and coming back part-way returns you to the step you were on with your shortcut already working.
- **"Set Up Later" is now "Skip Setup", and it asks first.** The old name promised something the button did not do: it did not set up later, it dismissed setup for good. The new one says what happens, and confirms before it does — telling you where setup went, since Scriber will not offer it again on its own. Everything it configures is still in Settings, and Scriber still points at whatever is missing from the menu bar and the main window.
- **Finishing setup now opens Scriber's window, including the very first time.** On any launch that began in setup — a genuine first run, or coming back to a setup you had closed unfinished — both ways out of setup closed it onto nothing at all. Scriber stayed running in the menu bar, but the window you had just finished setting up never appeared, and the Dock icon went with it. Redoing setup from an already-running Scriber was unaffected, which is why this went unseen.
- **Settings opens in sessions that never showed the main window.** If Scriber started straight into setup — because you closed setup unfinished and came back — `⌘,` and **Scriber ▸ Settings…** did nothing at all, silently, for the rest of that session. Settings could only be created by the main window, which in that session never existed. It no longer waits for one.
- **The menu bar no longer comes up dead when Scriber starts into setup.** With **Show in Dock** off, Scriber launched without a menu bar and took one afterwards — and macOS drew that menu bar without letting it work. Every menu was inert, the Apple menu included, until you clicked another app and came back, and `⌘,` did nothing. Scriber now decides whether it needs a menu bar before it finishes launching, so the one you get works from the start. Nothing changes about when the Dock icon appears.
- **Redoing setup starts at the beginning again.** It picked up wherever the previous run had reached — usually **Try it** — still holding that run's answers, because the setup window is reused rather than rebuilt. Redo Setup now builds a fresh one. Closing setup unfinished and reopening still resumes where you left off, which is a different thing to ask for.
- **Setup's shortcut test is quieter, and honest about what it has seen.** The big key cap lit up the moment you held the modifiers — `⌃⌥` lit it for `⌃⌥D`, before the letter — so it looked like the key had registered when it had not, and it then stayed lit until you released the modifiers rather than the key. It now lights for the whole chord and goes dark as you let it go. Pressing your shortcut there also made macOS play your alert sound, because nothing in setup was answering that keypress; the test takes it now. A near miss still sounds, which tells you the chord did not land.
- **Testing your shortcut during setup no longer starts a dictation behind the window.** Setup switches the shortcut on as you move from the shortcut step into **Try it**, and going **Back** left it on — so pressing the key to test it started a real dictation behind the setup window. With a shortcut that has a letter in it, it was worse than untidy: the keypress was swallowed before the step could see it, so the test never passed and **Continue** stayed greyed out, trapping you on the step unless you rebound to something else. The shortcut now does nothing on any step before **Try it**, where it is meant to be tried, and any dictation still running ends as you arrive.
- **The `···` menu's Delete could stop responding, then produce a stack of dialogs minutes later.** Deleting several entries quickly could leave Delete doing nothing at all — on that row and on every other row too — until some unrelated click woke the window up, at which point every suppressed confirmation appeared one after another, none of them saying which entry it belonged to. It is gone with the dialog itself.
- **A row's icons now accept clicks everywhere they light up.** The gray square that appeared under the pointer was 26 points across while only the 16-point glyph inside it took the click, so a five-point ring highlighted and did nothing.
- **Switching off your microphone mid-dictation no longer loses everything you had said.** Disconnecting a Bluetooth input while recording used to leave the timer counting beside a frozen waveform, and letting go then reported **Dictation failed / The recording ended before it could be saved.** — with nothing kept. The recording had in fact survived on disk the whole time; it just went unnoticed until the next launch, which quietly recovered it into History. Now the dictation ends the moment the device does, and an amber **Microphone disconnected** panel offers **Recover**, the same button a canceled dictation gets, which transcribes what was recorded and pastes it where your cursor is. It stays up for eight seconds, because it appears while you are still mid-sentence. Let it go and the dictation is waiting in History, as any other kept recording is. Where the recording was too short or too quiet to be worth anything, it says only **Microphone "…" disconnected** — no button, because there is nothing behind one.
- **Pressing the shortcut at the moment a microphone is disconnecting no longer answers with two words of macOS.** A device that is going away is still listed for a second or so after it stops being openable, and Scriber showed AVFoundation's own **Cannot Record** for it. It now reads **Microphone "…" is unavailable**, the same as when the device has already gone.
- **Reconnecting a microphone no longer restarts an input test it had killed.** Unplug the device the input meter is watching and the test stops with **The selected microphone is unavailable**, as it should — but plugging the device back in used to reopen the microphone and carry on metering, without being asked. Press **Check Input Level** again when you want it back.
- **Cancel no longer flickers in and out when you bring the pointer to the edge of a recording pill.** Resting the pointer just inside the pill could loop Cancel in and out around twenty times a second for as long as you left it there, without the pointer ever leaving the pill. The pill changed width to make room for Cancel, and changing width was itself what dropped the hover. The region that notices the pointer no longer moves.
- **The recording pill's timer no longer wobbles when Cancel and Confirm appear.** Hovering Cancel in and locking a dictation hands-free used to widen the pill, and the text was pushed one way by the controls and the other by the pill growing around it, on two schedules that agreed only once the movement had finished — so it swung about fifteen points and came back. The pill now holds one width and only the contents move.
- **The permission and API key pills no longer cut off their own captions — they no longer have captions.** **Permissions required** carried *"Enable Accessibility so Scriber can detect global shortcuts and insert text."* in a space 144 points too small for it, and the two credential captions overran by 18 and 26. The captions said what the title and the button already do: Review opens Settings on the tab naming the missing permission, and **ElevenLabs API key is missing** leaves nothing for a second line to add. Both pills are now single lines, 52 points tall rather than 60 like every other one-liner, and they share one width so that meeting the second right after the first does not read as the pill having moved. The full message is still in the main window's own warning, which is where it can be read at length.
- **Three pills no longer cut off what they were trying to tell you.** The one naming an unavailable microphone, **No words detected**, and **Transcription failed** were each given a width that had never counted the controls sharing their row, so their text ran out of room. Each is now measured against what it actually holds. **Transcription failed** needed more than width: even at 460 points — the widest a pill can be without moving the window — some of the messages Scriber writes for it were too long, so they were shortened to **ElevenLabs is unavailable** and **ElevenLabs rate limit exceeded**, and **Not connected to the Internet** became **No internet connection**. A message that comes back from ElevenLabs itself can still be longer than the line; the history entry holds all of it.
- **Opening Settings no longer costs memory for the rest of the session.** Its Dictation tab loaded every dictation you have ever made in order to show how many there were, and kept them for as long as Scriber ran — around 5 MB on a history of two thousand. It now asks the database for the number. The count is taken each time you open the tab rather than ticking up while Settings sits open.

## 0.9.4 (build 311) — 2026-09-05

A history release. The dictation list was rebuilt on the list AppKit already knows how to scroll, so it stays smooth however much you have dictated, and failed dictations stop collecting at the bottom of it — an entry whose recording is gone now leaves with it, on a schedule you choose.

### Changed

- **Dictation history follows the shape Notes and Mail use.** Every day is named above its own entries and the name stays with you as you scroll through that day, rather than appearing only in the window's titlebar. The cards each day sat in are gone; entries are separated by a rule the way a list separates rows.
- **You choose how long a failed or canceled dictation is kept, and the default is now 7 days.** Settings → Dictation replaces the **Delete unused recordings after 30 days** switch with a choice of **After 7 days**, **After 30 days**, and **Never**. If you had that switch on, you get the new default — 30 days was never something you picked. If you had turned it off, you get **Never**, which leaves everything where it is.
- **A failed or canceled dictation now leaves your history when its recording does.** Such an entry was kept forever after its recording expired, saying only that it could no longer be retried — nothing to read, nothing to copy, nothing to do. The entry and the recording now go together, as does any entry whose recording has gone missing. Dictations that produced a transcript are untouched. Entries already stranded this way are cleared the first time you open Scriber.
- **The main window has a maximum width.** A transcript column reads badly when it runs the whole width of a large display, so the window stops at a comfortable measure. **It can no longer be made full screen** — Fill and the green button grow it vertically only.

### Fixed

- **The dictation history scrolls smoothly however long it is, and no longer strands you on a blank page.** The incremental loading added in 0.9.3 is gone rather than patched: dragging the scrollbar down could load the whole history at once and leave the view past the end of it, showing nothing until you scrolled back up. The list now builds only the rows near what you are looking at and reuses them as they pass. A history of two thousand entries costs what sixty used to, and the day you dictated into three hundred times is no longer the one that stutters.
- **Typing in the search field no longer stutters.** Deleting was the worst of it — clearing the query goes from a handful of matches back to everything — and the field was waiting for the list to catch up. The field now stays ahead and the results follow a moment later.
- **Changing the recording-cleanup setting can no longer delete recordings while your history is unavailable.** If Scriber's history database failed to open — the state where the menu bar reports **Dictation history unavailable** — the app carried on with an empty stand-in, and changing that setting swept your real recordings against it, deleting the older ones as unreferenced. Present since 0.9.3.

## 0.9.3 (build 296) — 2026-09-04

A responsiveness release. Scriber spent most of a dictation's cost on work nobody could see — a history list rebuilding for a closed window, a login-item reading on the press and again every five seconds — and this removes it. Escape now cancels at any stage, and a dictation can no longer be left recording with nothing able to stop it.

### Added

- **Setup now says that Escape cancels.** The **Try it!** step explains it where the shortcut is first tried, and says that a canceled dictation waits in your history.

### Changed

- **The pill appears and goes faster.** Scriber no longer animates it on or off screen at all — it just puts it up and takes it down, and macOS's own brief fade is what you see. The old fade-out was never doing what it looked like it was doing: after a successful paste it drew no in-between frames, so the pill held at full strength and then vanished. A dictation tool should get out of the way when it is finished rather than perform on the way out.
- **The dictation history loads as you scroll it** rather than building every row at once, so scrolling a long history is smooth. With the main window open a dictation costs about a third less than it did.
- **The start cue is Frog rather than Blow.** A shorter, sharper sound, so the moment you hear the dictation begin is the moment it began.
- **Pressing the shortcut in the instant a dictation is being delivered is ignored**, the way a press during transcription already was. Delivery outlasts the pill by a fifth of a second, and longer when it fails, and a dictation starting inside that window raced the one still finishing.
- **Escape now cancels a dictation at any point, not just while you are speaking.** Pressing it while the pill reads **Transcribing…** used to hide the pill and paste the transcript into whatever you were doing a moment later. It now cancels: nothing is pasted, and the pill offers to recover the dictation instead.
- **Recover puts the transcript where you are standing now**, not where you were when you dictated — so changing your mind about which app the words belong in is a matter of canceling, moving, and recovering. The button that used to read **Undo** now reads **Recover**.
- **Pressing the shortcut while Scriber is still transcribing no longer says so.** It used to replace **Transcribing…** with **Still transcribing** for a second and a half, which took away the one thing on screen that was telling you what was happening. The press is now ignored and the pill carries on.
- **Dictating with no network says so straight away.** Scriber still records, then stops before sending anything and shows **No internet connection** — no attempts, no eight seconds of retries to tell you what was knowable at once. Your recording is kept, and **Retry** lights up by itself the moment you are back online.
- **Failures say what happened in plainer words.** "Could not reach ElevenLabs: The Internet connection appears to be offline." is now **Not connected to the Internet** — one sentence rather than Scriber's and the system's stitched together, and it no longer claims you are offline when you are not.
- **A dictation you thought better of says nothing.** Holding the shortcut, changing your mind, and letting go without speaking used to answer with **No words detected** and its alert sound. Under three seconds it now closes quietly; longer than that still tells you, because a dictation you actually gave and got nothing back from is worth explaining.
- **The retry notice dropped its countdown.** "Trying again in 3 seconds" is gone; **Retrying 2/3…** stays, and the notice is now the same size and shape as every other one.
- **Canceling a retry from history is silent.** It stops without a pill or a sound, the row keeps its own **Retry**, and the request still finishes and updates the row — there is no paste to prevent when you are already looking at the window holding the text.

### Fixed

- **A held dictation can no longer be left recording with nothing able to stop it.** Starting a new hold at the exact moment the previous transcript landed could lose the release, so letting go did nothing and the recording ran on until Scriber was force-quit. It took deliberate timing to hit, but it was reachable by anyone dictating quickly.
- **Scriber now does nothing at all while you are not dictating.** It used to ask macOS whether it was set to launch at login every five seconds, for as long as the app was running, and each of those took 21 to 30 milliseconds of the one thread every app on the Mac draws on. Nothing asked for it and nothing needed it that often.
- **A dictation costs a fraction of what it did when the main window is closed.** Finishing one used to spend about 370 milliseconds rebuilding the whole history list — filtering every dictation you have ever made, twice, then regrouping all of them by day — for a window that was not even on screen. Delivery was stuck behind that work, which made it look slow when it was not: it now completes in 33 to 46 milliseconds rather than about 150, and a shortcut pressed straight after a dictation is picked up almost at once instead of waiting up to a third of a second.
- **A transcription now gives up after 90 seconds.** On a Wi-Fi that connects but never reaches the internet — a captive portal, a hotel, a router with no route beyond it — a dictation could sit on **Transcribing…** indefinitely, because the request underneath it had no real time limit. It now fails, says **Connection timed out**, and leaves the dictation retryable.
- **The Copied notice goes as quickly as it used to.** It shares its look with the notice that appears when a dictation could not be pasted, and had been holding for as long — five seconds to read a receipt for something you asked for.
- **Retrying an old dictation that has no words in it now says so**, however short the recording was. The three-second rule that keeps quiet about a dictation you thought better of cannot apply to one recorded days ago — pressing Retry is the question being asked. The notice is a plain one-line pill without the **Check Input** button, since the input it would send you to is not what was wrong.
- **History rows that showed a transcript and a Canceled badge at once are repaired** when Scriber starts. A row holding a transcript has succeeded, so it now reads that way and stops offering a retry it cannot perform.
- **A canceled dictation keeps its place in your history.** Whatever the transcription came back with is saved to its row and reported nowhere else, so it cannot interrupt a dictation you have already started, and **See History** always finds the one you canceled.
- **The pill comes up as soon as you press the shortcut.** It used to take somewhere between 55 and 110 milliseconds to appear, and almost all of that was two things that had no business being in the way: Scriber asked macOS whether it was set to launch at login — on every single dictation — and then waited for the start sound to begin playing, which takes about 45 milliseconds if your speaker has gone to sleep. Neither is asked before the pill now, and it appears in about 10 milliseconds. The sound still plays on the press, just no longer ahead of what you are waiting for.
- **The pill no longer flashes a stretched capsule** on its way from **Recover canceled dictation?** to a one-line **Transcribing…**. It was drawing the small pill at the big panel's height for as long as that phase lasted — about a second and a half — because the pill was being measured while it still held the panel it was leaving.

## 0.9.2 (build 261) — 2026-09-01

A delivery release. Scriber's paste engine was rebuilt around a single question — did the app you were dictating into actually take the transcript — and everything that used to guess at the answer is gone.

### Changed

- **The pill goes away as your dictation is sent**, rather than spinning while Scriber works out whether it arrived. If it did not arrive, the notice appears a moment later. The total time is unchanged; the waiting is no longer yours to watch.
- **Every dictation is quicker.** A delay before each paste turned out to be waiting for something that had already finished, and a dictation that cannot be delivered now reports in about a second rather than closer to three.
- **A dictation that could not be pasted no longer makes Scriber's own alert sound**, so where you used to hear two you now hear one — the app you were pasting into may still beep on its own. Forgetting to put a cursor somewhere is not something going wrong, and the notice that appears is large, tinted, and stays for five seconds. Sound is kept for what you could not have caused: no words heard, no microphone, no sound reaching it, transcription failing. Being refused at a password field sounds too, because that one is Scriber declining rather than reporting.

### Fixed

- **Dictation now lands in apps you have just opened.** Dictating into an app you had just opened or just switched to — Calendar's search field, Notion straight after ⌘Tab — failed most of the time, while pressing ⌘V yourself at the same moment worked. Scriber was asking the app's own **Edit ▸ Paste** menu item, and opening that menu takes the cursor out of the very field being pasted into, so by the time Paste ran there was nowhere for the text to go. It could also freeze Scriber for several seconds against an app that was still starting. Scriber now asks the one way your own hand does, and nothing else.
- **Scriber no longer reports a dictation delivered when it was not.** A web page rearranging itself, or a text box simply disappearing, could be taken as proof your words had arrived — so a dictation that went nowhere was reported as pasted and you found out by looking. Delivery is now confirmed by one thing: the app actually taking the transcript.
- **Scriber now says why it will not paste into a password field.** It has always refused — dictation must never be typed into a password box — but it refused silently behind the same "Copied to clipboard" notice as any other failure, so the one thing worth saying was the thing not said. It now names what happened and tells you the transcript is on your clipboard if you meant it.

## 0.9.1 (build 234) — 2026-08-27

If you installed Scriber with Homebrew, take this update with `brew upgrade --cask scriber` rather than the disk image. Dragging a download over a Homebrew install leaves Homebrew describing an app it no longer put there. From 0.9.1 onward Scriber says so itself; 0.9.0 could not, which is why it is written here.

### Added

- **Settings now tells you about ElevenLabs' training default as well.** Setup has said so since 0.9.0, but anyone who set Scriber up before that step existed — or pressed past it — had nowhere to go back to. The ElevenLabs tab now carries **Configure Data Use…**, which opens the same guidance setup shows, alongside a **Privacy Policy** button and a help button saying where your recordings go and what stays on your Mac.
- **Setup's "Where to find it" now spells the route out.** It showed a screenshot of ElevenLabs' menu and left you to read the numbered marks off the picture. It now gives the steps in words above it — including the last one, switching the setting off and then pressing **Update your choice**, which the screenshot never covered and which is where someone flips the switch, closes the window, and changes nothing. The panel scrolls, so it still works when setup is running on a short screen, and its **Done** button stays put at the bottom rather than scrolling away with the content.

### Fixed

- **The Window menu can no longer freeze your Mac.** It listed **Scriber**, **Settings**, and **Set Up Scriber**, and choosing **Set Up Scriber** with setup already finished — which it is, for anyone past their first run — put the app into a loop it could not leave, taking the whole Mac down with it until it was force-quit. That item opened setup without any of the checks Scriber's own routes make. None of Scriber's windows appear in the Window menu now; open them from the menu bar item, Command-comma, or the pill.
- **Setup now fits a screen too short for it.** Its window was a fixed 700 points tall and could not be resized, so on the most scaled display settings — the ones people choose to make everything bigger — the bottom of the window fell past the edge of the screen, taking the button that moves to the next step with it, and setup could not be finished at all. It now opens at the tallest height the display can actually show, and its bottom edge can be dragged shorter still. A step's content scrolls rather than being squeezed, and the buttons stay where they are at the bottom. Steps also stopped scrolling when they had no reason to: every one of them was laid out against a height 32 points taller than the space it had, so even the welcome page — which is a logo and two sentences — could be nudged. The width never changes.
- **Opening a Scriber window no longer throws away what you were saying.** Pressing `⌘,` during a dictation canceled the recording — and canceled it while opening nothing at all when Settings or the main window was already in front. You can now start a dictation, open Scriber to look something up, keep talking, switch back to where the text is going, and stop: the whole transcript lands there, including what you said while the window came up. Where the text goes is decided when the transcript is ready rather than when a window opens, so the trip costs nothing.
- **A notice about a finished dictation now stays until you answer it.** Pressing `⌘,` took the pill down on the way to Settings — including a canceled dictation's offer to undo, which was simply lost. Opening Settings from the menu bar left the same pill alone, so the two routes disagreed about the same window. Only the pill's own buttons retire it now, however a window is opened.
- **Nothing that switches the dictation shortcut off can be pressed while a dictation is running.** **Redo Setup**, **Check Input Level**, and every control under **Shortcut** — each preset, your own recorded chord, and **Record** — are grayed out until the dictation ends. They refused a click in silence before, or, in the presets' case, did not refuse at all. It matters because the shortcut carries `Escape` as well: changing or stopping it mid-dictation left a recording you were *holding* the keys for with no way to stop it from the keyboard, only the ten-minute cap. **Redo Setup**'s confirmation now closes itself if a dictation starts while it is on screen. Pressing its button during a dictation used to build a setup window over and over that never opened, leaving the pill's timer and waveform stuttering.
- **Setup no longer carries a dictation off its last step.** Starting a dictation on **Try it!** and then pressing **Back** or **Skip** — or closing setup outright — left it recording into a box that was no longer there, on steps whose controls are switched off while one runs. Leaving that step now ends the dictation, however you leave it. This is setup's rule alone: everywhere else in Scriber a dictation survives whatever you open.
- **Installed with Homebrew? Scriber now tells you to update with Homebrew.** The update offer used to send everyone to the release page, which is the wrong move for a Homebrew install — dragging a download over it leaves Homebrew describing an app it no longer manages. Scriber recognizes how it was installed and offers `brew upgrade --cask scriber` instead, with a button to copy it. The menu bar's update item takes you to that command in Settings rather than to a download, so neither place can send a Homebrew install the wrong way.
- **Scriber no longer offers you the version you just installed.** Taking an update left the offer sitting in Settings and the menu bar for up to a day afterwards, so a freshly installed Scriber told you to update to the version it already was. The offer is now dropped as soon as it stops naming something newer than what is running.
- **Settings' Updates section reads more cleanly, and stops shuffling while it checks.** The row carried the version and two buttons side by side, and pressing **Check for Updates** nudged the version along as the spinner appeared. It now gives each control a line of its own, and the version stays put. Versions are written the way the releases are tagged — `v0.9.1` — everywhere you meet one, and when nothing newer exists the row says when it last looked, so pressing the button visibly does something.
- **Settings no longer hides the top of a tab behind a blank strip.** A tab with more in it than fits used to scroll its content into an opaque band under the toolbar, so the first card could sit entirely out of sight with nothing on screen to say it was there. Content now passes under the toolbar's glass, the way the main window's list already did, and stays visible through it.
- **Settings opens each tab at its top.** It used to come back wherever you left it — close it half-way down the General tab and the next opening started there, with the settings above it out of sight. Which tab you were last on is still remembered, because that is somewhere you chose to be; where you had scrolled to is not.
- **The menu bar keeps its warnings together.** A missing permission and an unusable key were drawn in separate groups, divided from each other as though they were different kinds of thing. They now sit together, with an available update in a group of its own — an offer is not a warning.

## 0.9.0 (build 217) — 2026-08-24

### Added

- **Scriber is now a download.** It is signed with an Apple Developer ID certificate and notarized by Apple, so you can install it from a disk image or with `brew install --cask gafiegarcia/scriber/scriber` and open it without macOS refusing to run it. The image opens arranged, with Scriber on the left, an **Applications** shortcut on the right, and an arrow between them. Building from source is no longer the only way in.
- **One shortcut now does both kinds of dictation.** Hold it and talk, and letting go stops. Or tap it, and Scriber keeps listening with your hands free until you tap again. There used to be two separate shortcuts, and setup only ever taught the first — so hands-free was something you found in Settings or never found at all, and on a keyboard with no `fn` key you could not reach it even then. Your existing Hold shortcut carries over as the one shortcut; the separate hands-free binding and the switches that turned each one off are gone.
- **Setup has been rebuilt as seven steps, one decision each.** It used to be a single scrolling page that asked for everything at once and required almost none of it — the microphone was never actually tested, hands-free dictation was never mentioned, and setup finished without you ever dictating. Now each step asks one thing, will not move on until that thing is genuinely done, and the last one before the end is a real dictation into a box, so the first time Scriber works is before setup closes rather than after. If you would rather skip the whole thing, **Set Up Later** on the first step drops you into the app, and Settings tells you what is still missing.
- **Setup tells you that ElevenLabs trains on your recordings unless you say otherwise.** New accounts have **Improve models for everyone** switched on, buried three levels into a profile menu. Setup now says so on its own step, shows you where the switch is, and notes that turning it off only covers what you send afterwards.
- **Setup makes you speak before it moves on.** The microphone step shows a live meter and stays put until it actually hears you. If it never does, **Continue without testing** is there from the first second, next to a link to the input volume setting that is usually the reason.
- **Setup and Settings offer the same three shortcuts, and setup makes you press yours once before moving on.** `fn`, `Right ⌘`, or `Right ⌥` — or record your own — shown as a key that lights up when you press it, and setup will not go on until the one you chose has actually reached Scriber. Most keyboards Apple did not make have no `fn` key that macOS can see, because the key is handled inside the keyboard and never reaches the Mac, so the old setup left those users pressing a shortcut that could never work with nothing on screen to say so.
- **Scriber can tell your left ⌘ and ⌥ from the right ones.** Nothing on a Mac starts a shortcut with the right-hand key, which makes `Right ⌘` and `Right ⌥` free to hold on their own — and the closest thing to `fn` that a keyboard without one has. A shortcut bound to the right key ignores its left twin, and `Right ⌘+Right ⌥` together works as well. Binding a left one instead is refused with a note pointing at the right.
- **Setup says so when macOS will not allow launching at login.** Ticking **Launch Scriber when I log in** on the last step answers straight away: if you have Scriber switched off under **Background App Activity** in System Settings, the tick clears, setup explains that macOS is holding it off, and a button takes you to the Login Items settings. Only you can switch it back on there; Scriber cannot do it for you.
- **The Permissions tab now mentions Screen & System Audio Recording.** It is the permission Scriber asks for when you turn on muting, and the only one macOS will not report the answer to — so the row says that plainly, points at the right pane, and claims no status it cannot know.
- **A permission you have already granted now offers a way back to it.** Each row on the Permissions tab opens the exact System Settings pane holding that grant, so reviewing or withdrawing one no longer means knowing where macOS keeps it.
- **Settings' General tab shows which Scriber you are running.** A Version row gives the version and the build number — the pair a bug report needs to tell two installs apart — with **Check for Updates** beside it. **Report a Bug…** opens a new issue on GitHub.
- Scriber tells you when a newer version has been released. It asks GitHub once a day and, when there is one, adds an item to the menu bar that opens the release page. It never downloads or installs anything by itself, and the check can be switched off in Settings → General.
- Setup starts with the Mac's built-in microphone selected, marked **(Recommended)** in the input list. You can still pick any other input.
- Setup and Settings now say where an ElevenLabs API key comes from, with links to create an account and to make a key, and name the Speech to Text access it needs. The key field used to be blank with nowhere to go.

### Changed

- **Mute other audio while dictating** is now off until you switch it on, and switching it on asks macOS for access there and then. It used to be on by default, so the permission arrived in the middle of a first dictation — with the shortcut still held down, and the app frozen until you answered. macOS calls it "System Audio Recording", which sounds far broader than what Scriber does with it; muting works whether you allow it or decline, because Scriber never reads what other apps play. Other apps also get their sound back a moment after a dictation rather than the instant it ends, which is what used to be heard as a glitch. Your existing setting is unchanged.
- Scriber now runs on **macOS 26 or later**, rather than requiring macOS 27. On macOS 26 the dictation pill keeps its glass appearance but does not respond to interaction, which is the only visible difference.
- **Settings has been redesigned around what each group actually says.** Seven section titles that only restated the rows beneath them are gone, the two that remain carry their explanation above the card rather than below it, and every caption is now the size macOS itself uses. Nothing is titled unless the title tells you something the rows do not.
- **The Settings window no longer resizes.** It is a fixed 660×520, so every tab looks the way it was designed to whatever else is in Settings, and a tab with more in it than fits simply scrolls. It used to grow with whichever tab had the most in it, which meant no two Macs agreed on how Settings looked.
- **The gear button has left the main window's toolbar.** Settings opens with ⌘, or from the Scriber menu, and every message that offers to fix something still opens it directly.
- **The ElevenLabs tab reads as one thing.** The key field and **Save API Key** share a row as they do in setup, **Remove API Key…** sits apart on its own, and the credits card leads with your plan and its reset date, says when it was last checked in plain relative time, and stops repeating the word the section title already carries.
- **Scriber says "dictating" everywhere.** The same moment was called dictating, recording, and "when recording starts" depending on where you read it.
- macOS asks for your login Keychain password once, rather than after every reinstall. The signature no longer changes between builds, so the permission you grant sticks.

### Fixed

- **Dictating no longer costs a third of a processor core.** A dictation sat at about 42% CPU on an M4 and Settings' input test at about 55%, against roughly 2% for actually listening to the microphone. Almost all of it was Scriber redrawing every open window and the menu bar ten times a second to move a level meter neither of them shows, plus an animation smoothing a meter that refreshes ten times a second anyway. Both are gone; the meter now steps rather than glides.
- **Canceling a dictation went silent, and threw away audio you could have recovered.** Every cancel was being treated as a slipped finger: no sound, no **Canceled** message, and no retryable recording kept — even for a long dictation with speech in it. Typing during a held dictation also discarded it at any age, rather than only in the first second where a stray key is a mistake.
- **Redo Setup** now starts at the beginning instead of opening on the last page of the run before it — and its **Done** button finishes setup, rather than closing the window while the main window went on saying setup was not finished.
- Setup remembers which step it was on. Granting the microphone, which macOS answers by offering to relaunch Scriber, now comes back to the step that asked instead of starting over.
- Setup no longer claims your ElevenLabs key is **Verified** when it is not there. Deleting the key from Keychain Access left setup showing a green tick and letting you carry on, because the tick was reading a remembered answer rather than looking for the key — so setup finished and the first dictation failed with nothing having warned you.

### Removed

- The **"Microphone cut out"** warning is gone. It was meant to tell you when your microphone stopped sending audio partway through a dictation, but Bluetooth earbuds send literal silence between phrases, so it fired on an ordinary pause before you stopped recording — announcing that part of your dictation was missing when all of it had arrived. A microphone that sends nothing at all is still reported, as before.

## 0.8.8 (build 143) — 2026-08-14

Entitlement-free, locally signed, not notarized.

### Fixed

- **Launch at login** now shows what macOS actually has. Turning Scriber off in System Settings' Login Items used to leave the switch on in Scriber forever, since nothing ever looked; it now follows within a few seconds, taking **Start in the background** with it. If macOS is holding Scriber switched off under **Background App Activity** — a state Scriber cannot undo for you — turning the switch on says so and offers a button straight to Login Items, instead of quietly flicking back off. Leave it off and Scriber says nothing: it is your setting to make.
- Scriber opens its main window when macOS starts it at login, rather than only when there happened to be a window left open to restore. Quitting with the window closed used to mean the next login brought up the menu bar icon and nothing else, with no setting to explain it.
- The **Window** menu no longer drops half its items a moment after you open it. **Close ⌘W**, **Fill**, **Center**, **Move & Resize**, and **Full Screen Tile** stay put for as long as the menu is open.
- Tapping the dictation shortcut quickly several times no longer leaves Scriber unable to record. It could refuse every dictation afterwards with "the microphone recording could not start" until the app was quit and reopened, and in some cases froze the app outright with the pill stuck on screen.
- A quick tap no longer makes the built-in speaker pop. The start sound is no longer cut off partway through, which is what produced the click.
- **Dictating with Bluetooth headphones no longer freezes the Mac for about a second.** Opening the microphone pulls a headset out of music mode into call mode, and Scriber used to sit and wait for that on the same thread that handles every keystroke — so anything typed during the pause piled up and arrived late. The microphone now opens out of the way, and silencing other audio does too.
- Tapping the shortcut repeatedly no longer leaves notices behind it. A tap pair too brief to have held any speech used to come back with "No sound from the microphone", and a tap landing during one got "Still transcribing". That message is meant for a dictation given into a microphone that was muted or turned down, so it now waits for one long enough to have been that.
- Typing during a held dictation cancels it from the moment the shortcut goes down. There was a short window at the start where another key — `fn`+delete above all, which is forward delete and starts a dictation on the way past — did not reach Scriber at all, so the dictation it began carried on regardless.
- Opening Settings or the main window during a dictation now actually ends it. The pill went away but the microphone stayed open behind the window.
- **Pressing the shortcut answers immediately.** The pill and the start sound used to wait for the microphone to open, which on a slow input meant a second of nothing at all. They now arrive on the press, whatever you are recording with, and the timer and level meter start when the microphone is really listening.

### Added

- Settings' General tab has **Start in the background**, beneath **Launch at login** and on by default. When macOS starts Scriber at login it comes up as a menu bar icon alone — no window, and no taking the front from whatever you were doing. It covers logins only: opening Scriber yourself always shows the window. It grays out while Launch at login is off, since it has nothing to govern then.
- Settings' ElevenLabs tab tells you what percentage of your credits is left, beside the bar that shows it.
- Settings' Sound tab has a **Check Input Level** button that shows your microphone's level as you speak, and an **Open Sound Settings** button beside it. Input volume is a macOS setting rather than a Scriber one, so a level that stays flat now points you where it can actually be fixed.
- Scriber now tells you when your microphone stopped sending audio partway through a dictation, instead of handing back a transcript quietly missing its second half. macOS can mute a microphone after recording has already begun — an input volume slid all the way down does it — and the recording sounds fine right up until it doesn't. The pill says so with **Check Input**, alongside the other microphone warnings — including when your dictation was copied to the clipboard rather than pasted, which used to report plain success.

- VoiceOver now names the two buttons in Settings' Keyterms list. The help button announced as its icon, and each term's remove button announced identically to every other, so nothing said which term it would delete; it now names its own term.

### Changed

- Dictation history has more room in it. A card's entries sit further off its sides and stand taller, and the time down the left has even space either side of it instead of being pushed up against the card's edge with a gulf between it and the transcript.
- Every row in Settings sits a little further off the sides of its card, and a keyterm in the added-terms list has more room around it.
- Settings keeps a setting and its own explanation together. A dividing line now falls only between one setting and the next, so the Sound tab's two switches read as two settings rather than four, the microphone level test reads as one thing rather than three, and the note about shortcuts sits under the group it describes instead of inside it.
- A press too quick to have been a dictation now closes in silence. A slipped finger, or `fn` pressed as part of a shortcut aimed at something else, used to answer with an alert sound and a pill; now the pill just closes and nothing is said. This also ends the occasional "Audio too short" failure from ElevenLabs: Scriber's own floor used to sit exactly on the 100 ms minimum the API accepts, so a recording rounding a hair under it was sent and refused.
- Canceling a dictation no longer looks like something went wrong. The recovery pill drops the amber tint and the warning triangle and reads in the app's plain colors; **Undo** is still there if you want the recording back.
- The cancellation pill and the "No words detected" pill now close after 5 seconds instead of 6.
- The toolbar warning's popover is a little narrower, and its message sits closer to the sides of the box instead of leaving a wide margin there.
- The **Usage** section on Settings' ElevenLabs tab is now called **Credits**. The bar shows what is left and drains leftward as credits are spent, so a section called Usage read backwards against it. The pill that appears when your credits run out now offers **View Credits** rather than **View Usage**, matching the section it opens.

## 0.8.7 (build 100) — 2026-08-06

Entitlement-free, locally signed, not notarized. The app itself is unchanged from `0.8.6`; this release opens the source.

### Changed

- Scriber is now under the MIT license instead of GPL-3.0-or-later.

### Removed

- The retired Electron implementation is no longer in the repository. It stopped at `0.6.0` and remains in Git history.

## 0.8.6 (build 99) — 2026-08-05

Entitlement-free, locally signed, not notarized.

### Fixed

- Scrolling a long dictation history is noticeably smoother. The titlebar's day label was rewriting itself on every scroll frame regardless of whether the day it named actually changed, and each rewrite invalidated the whole history list, forcing it to regroup every record in the history on every frame.
- The Keyterms field in Settings' Dictation tab no longer shrinks the instant you type or overflows past the Add button on a long entry. It's back to a fixed width, sized for the short word or phrase a keyterm actually is, and its placeholder and typed text stay left-aligned instead of hugging the field's right edge.

### Changed

- Times in the dictation list line up. The hour is zero-padded, so `08.30` sits directly under `10.30` instead of hanging a digit short of it; your Mac's locale still decides the separator, the 12- or 24-hour clock, and any AM/PM.
- The failure cue is your Mac's own system alert sound, played at your alert volume, rather than a fixed sound Scriber picked. The start and cancel cues are different system sounds too.
- The keyterms you've added now sit in their own card under the field that adds them, one row per term with a divider between them, instead of each reading as its own settings row with the same divider treatment as Language or the filler-word toggle. Rows are roomier too, so the delete button on a crowded list is easy to tie to the entry beside it at a glance.
- The Keyterms row no longer spends a permanent caption line explaining what a keyterm is. Click the small **ⓘ** beside **Keyterms** for the same explanation in a popover.

## 0.8.5 (build 79) — 2026-08-04

Entitlement-free, locally signed, not notarized.

### Fixed

- Holding a shortcut bound to a key, such as `⌘⇧D`, no longer stalls the Mac. macOS repeats a held key about eleven times a second, and Scriber read each repeat of the chord you were holding as you starting to type — which canceled the recording and let the next repeat start a new one, several times a second, with all of it running inside the callback the whole system's keyboard and mouse input waits on. A held Hold or Toggle chord is now one press and one release, and none of the work it triggers happens inside that callback. A modifier-only shortcut such as the default `fn` never showed this.
- A refused shortcut no longer leaves the recorder listening. It used to keep a keyboard monitor that swallowed every keystroke, so nothing in Scriber could be typed into until the window was closed.

### Added

- Shortcuts macOS already owns are refused with a reason: any chord whose only modifier is `⌘`, a single modifier held on its own, and the system combinations for screenshots, Mission Control, spaces, Spotlight, input sources, the character viewer, the Dock, locking, logging out, force quit, full screen, zoom and the other accessibility bindings, keyboard navigation, and Help. Scriber's shortcuts are taken from every app at once, so a binding on `⌘C` would replace copy everywhere.
- `Escape` closes the Settings window, unless a shortcut recorder is capturing — where it still cancels the capture — or a confirmation is on screen.
- Return adds the keyterm in the field.

### Changed

- Settings is five tabs — General, Dictation, Sound, ElevenLabs, Permissions — instead of one long scrolling pane, and every route that opens Settings to fix something now lands on the tab that owns it.
- The microphone input picker sits under Sound, beside the sounds Scriber plays and the option to mute other audio.
- Clearer labels throughout Settings: the sounds setting says what you will actually hear, keyterms explain what they are for, "Hands-free Toggle" is now "Hands-free Dictation", "Redo Onboarding…" is "Redo Setup…", and "Remove Key…" is "Remove API Key…".
- The day label in Dictation and the Settings section headers sit a little left of the cards they name, so the content is what reads as indented.

## 0.8.4 (build 64) — 2026-08-03

Entitlement-free, locally signed, not notarized.

### Changed

- The day a group belongs to is now named in a strip inside the window's titlebar rather than on a band pinned inside the list. The strip shares the titlebar's own material, so scrolled entries pass under one continuous surface instead of meeting an opaque band and then a translucent one.
- The empty Dictation history now reads "No Dictations Yet" on its own, without the sentence that followed it.

## 0.8.3 (build 63) — 2026-08-03

Entitlement-free, locally signed, not notarized.

### Changed

- The floating pill now shows Cancel while holding a recording, not only once it locks into hands-free. Locking in now only animates Confirm into the pill instead of both controls.
- Cancel during a held recording only appears once the pointer is over the pill, which widens to make room and narrows back out when the pointer leaves; Escape still cancels without hovering. Hands-free continues to show Cancel unconditionally.
- The pill's top and bottom edges now catch a faint highlight, so its glass reads as a lit edge rather than a flat panel.
- The pill's outcome tint is stronger in light mode. Light glass washed the accents out far enough that a green success and an amber warning looked the same, which is the one thing that tint exists to tell apart.

## 0.8.2 (build 47) — 2026-08-02

Entitlement-free, locally signed, not notarized.

### Fixed

- Speech-to-Text-only ElevenLabs keys remain verified and usable without account-usage access. When current credits cannot be read, Settings now identifies and subdues the cached values as last-known information and offers one retry action instead of presenting stale usage as current beside two refresh buttons.
- Turning Scriber's Accessibility access off while it was running could lock up the whole Mac for about a minute — the pointer still moved, but clicks, the Dock, and the keyboard all stopped responding. Scriber kept switching its shortcut monitor back on after macOS switched it off, and because every event on the machine passes through that monitor, the two fighting held up everything else. Scriber now shuts the monitor down instead.

### Changed

- The floating pill now tints toward its outcome — amber for a recoverable problem, green for a copied or pasted result — and its body is clickable wherever a button already was, with the same link cursor. A recording or an in-progress pill still takes no click.
- The copied-result pill's title always reads "Copied to clipboard," with the live reason underneath, and every "Open"/"Open History" button now reads "See History."
- When automatic paste can't find a focused text box after dispatching Paste, the copied-result pill now says "No text box was focused to paste into" instead of telling you to select one.
- The app icon has a lighter shadow so its shape reads more cleanly in the Dock and Finder.
- Every permission button now says "Allow," in Settings and in onboarding alike. The buttons used to change their own label — "Allow" or "Open Settings" — depending on how far macOS thought you had got, which told you nothing you wanted to know and, for Accessibility, sometimes did nothing at all. One button, one word, and it always takes you to the place that can grant the permission.
- The Accessibility "Allow" button opens System Settings and nothing else. It used to also raise the system permission prompt, so two things appeared at once — and since that prompt cannot grant the permission, granting it in System Settings left the prompt stranded on screen.

## 0.8.1 (build 39) — 2026-07-31

Entitlement-free, locally signed, not notarized.

### Changed

- Opening the main window now puts the cursor in the toolbar's search field, so the first thing you type searches instead of pressing a button on the first entry. Switching back to a window that was already open leaves your place, and your text selection, alone.
- The workspace name in the toolbar is plain text. It was the only thing in that group that looked tappable while doing nothing.
- Row separators inside a day card now reach the card's edge.
- The pinned day label lost its outlined capsule. It now sits flat against the page in the same color, so entries scrolling past simply disappear under it instead of sliding behind a visible shape.

## 0.8.0 — 2026-07-30

### Changed

- Settings has moved out of the main window into its own window, and the sidebar it lived in is gone. The main window's toolbar now carries the workspace name, the dictation count, and search. Settings opens with `⌘,`, from the app menu, or from the menu bar item.
- Dictation history now scrolls under that toolbar, keeps the day label pinned while its day is on screen, and gives each day one transparent card. The transcript returns to the standard text size.
- Missing permissions and an unusable key no longer take the top of the history page. They appear as a warning control in the toolbar whose popover lists every unresolved condition at once, and they leave when resolved.
- Copy confirmations arrive in a stack in the window's bottom-right corner, tinted by outcome.
- Hands-free recording now puts Cancel on the pill's leading edge and Confirm on its trailing edge, animating both controls in when a held recording locks.
- Shortcut labels put `fn` before the other modifiers.

### Fixed

- Focusing Scriber no longer respawns an unchanged missing-permissions pill or restarts its dismissal timer.
- Scriber no longer crashes shortly after launch when the missing-permissions warning appears.

## 0.7.0 (build 30) — 2026-07-29

The first release without a prerelease suffix. It does not claim v1 polish; it marks the point where versions move by plain semver instead of alpha numbering. See [`docs/VERSIONING.md`](docs/VERSIONING.md).

Entitlement-free, locally signed, not notarized.

### Added

- Settings can remove the stored ElevenLabs key, so recovering from a bad key no longer means opening Keychain Access.
- Settings can send you back through onboarding.

### Changed

- Deleting a single dictation now asks for confirmation, matching Clear Dictation History. A transcript has no undo, and deleting one entry was the only destructive action in the app that happened on a single click.
- Recording a shortcut finishes the moment you release a key, instead of waiting for you to let go of all of them.
- Reworked Dictation history into calmer day-grouped cards, moved Clear Dictation History into Settings, and refined row controls and spacing through live review.
- Regrouped Settings and added the standard Settings, search, and sidebar keyboard routes.
- Rendered the menu-bar mark at its true vector aspect ratio instead of rounding its fractional width, kept it stable during normal work, and reserved its warning state for conditions that prevent dictation.

### Fixed

- The setup window no longer opens partly off the bottom of the screen, under the Dock. It is centered and sized to the display every time it appears, and its steps scroll if they ever do not fit.
- A microphone that produces no sound at all — muted, wrong device, input volume at zero — now says so, instead of the dictation vanishing with no transcript, no history entry, and no warning. It is reported separately from a recording that did carry sound but produced no recognizable words.
- The pill confirming a transcript reached the clipboard stays long enough to read after a History retry, and both routes to the clipboard now say the same thing.
- Empty ElevenLabs results now produce an actionable microphone warning instead of disappearing silently.
- In-flight dictations remain hidden until an outcome exists, while explicit retries stay visible.
- Launch-time permission pills no longer trigger SwiftUI/AppKit update cycles, and the launch smoke check no longer activates or visibly duplicates Scriber.

### Known limitations

- The floating day label never appears while scrolling Dictation history. Being redesigned rather than repaired.
- The missing-permissions pill reappears and restarts its timer whenever a Scriber window gains focus, so it stays on screen through the System Settings trip it is asking for.
- Command-period does nothing inside the Clear Dictation History dialog. Clicking Cancel works.

## 0.7.0-alpha.8 — 2026-07-27

- Preserved native bundle build 14 after fixing the main window reopening when Command-W was pressed soon after launch.
- Moved the local development team setting out of the Xcode project while preserving the Release signing requirement.
- Recorded the first end-to-end run of the native UI suite.

## 0.7.0-alpha.7 — 2026-07-26

- Preserved native bundle build 11 after the full-codebase review and signed cross-app acceptance pass.
- Moved delivery to the cursor focused when transcription completes and followed keyboard focus into nonactivating panels such as Raycast.
- Removed Accessibility work from recording start, reported unusable credentials at launch, protected recovered history from overwrite, and added 30-day retained-audio expiry.

## 0.7.0-alpha.6 — 2026-07-23

- Preserved native bundle build 7 with a dedicated SwiftData history store, orphaned-audio recovery, and the long-lived local Release signing identity.

## 0.7.0-alpha.2 — 2026-07-23

- Preserved the final bundle-build-3 checkpoint using provisioned Data Protection Keychain storage before the personal-use login-Keychain transition.

## 0.7.0-alpha.1 — 2026-07-22

- Preserved native bundle build 3 as the first intentionally frozen personal-use source snapshot.
- Included shortcut-driven dictation, local history, retryable transcription, automatic insertion, copied fallback, and credit-free automated coverage.

The names `0.7.0-alpha.3`, `.4`, and `.5` were used while discussing installation candidates, but no Git tags with those names were created. They are not releases and therefore do not receive changelog entries.

Electron `0.6.0` and earlier belong to the retired Electron implementation. Its source and changelog were never tagged under their own version; they remain in Git history, and `v0.8.6` is the last tag whose tree still contains them.
