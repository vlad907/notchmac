# Perch

A modular productivity hub that lives in the notch area of the Mac screen. Menu bar agent, no Dock icon, all data local.

Status: shell, module system, Media (Spotify and Apple Music), Windows (snapping), Clipboard (history) and Pomodoro are built. Requirements are in [.claude/prds/perch.prd.md](.claude/prds/perch.prd.md), the plan in [.claude/plans/perch.plan.md](.claude/plans/perch.plan.md).

## Requirements

- macOS 14 or later
- Swift 5.10 or later. The Command Line Tools are enough; full Xcode is optional.

## Build and run

```bash
Scripts/bundle.sh          # release build -> build/Perch.app
open build/Perch.app
```

The app is signed with the keychain identity "Perch Local Signing" if it exists (or the one named in `PERCH_SIGN_IDENTITY`), otherwise ad hoc. An ad-hoc signature changes on every build, which makes macOS forget the app's Accessibility and Automation permissions; a self-signed code-signing certificate with that name avoids this.

`Scripts/bundle.sh debug` makes a debug build. `UNIVERSAL=1 Scripts/bundle.sh` adds an Intel slice (not yet verified on an Intel Mac).

Quit from the menu bar icon, or right-click the notch.

With Xcode installed you can also open `Package.swift` directly.

## Test

```bash
Scripts/test.sh
Scripts/test.sh --filter ModuleStore
```

Use the script rather than plain `swift test`: without Xcode, SwiftPM needs to be told where the Swift Testing framework is, and the script does that.

To look at the UI without running the app, render it to PNG files:

```bash
PERCH_SNAPSHOT_DIR=/tmp/perch-snaps Scripts/test.sh --filter Snapshot
```

## Architecture

```
Sources/Perch/            entry point only
Sources/PerchKit/
  Shell/                  the notch window and its behaviour
  ModuleCore/             module contract, registry, store, strip rotation
  Settings/               settings store and window
  Modules/<Name>/         one folder per module
  Support/                design tokens, scheduler, launch at login
Tests/PerchKitTests/
```

**Shell.** `ScreenManager` keeps one `NotchWindowController` per chosen display. Each owns a `NotchPanel` (borderless, non-activating, above the menu bar, on every Space) and a `NotchViewModel`, the collapsed/expanded state machine. `NotchGeometry` is pure maths from screen metrics to the notch rectangle; a display with no notch gets a simulated one. The window is resized to match the state, so clicks outside the visible shape reach the app underneath. The panel takes keyboard focus only when a text field in it is clicked.

**Modules.** `ModuleStore` holds which modules are enabled, their order and the default. A module instance exists only while it is enabled: enabling creates and activates it, disabling deactivates and releases it. That is what guarantees a disabled module does no work.

**Collapsed strip.** Modules post a `LiveActivity` through their context. `LiveActivityRotator` picks which one shows. It schedules nothing unless two or more are present.

**Time.** Nothing creates a `Timer` directly. Delayed work goes through `Scheduling`, so tests drive time with a fake clock (`ManualScheduler`).

**Rules.**
- A module depends on `ModuleCore` and `Support` only, never on another module or on `Shell`.
- A module stores settings through `context.defaults` (namespaced) and files under `context.storageDirectory`.
- View models hold logic; views only render them.
- Sizes, colours and animations come from `DesignTokens`.

## Adding a module

1. Create `Sources/PerchKit/Modules/<Name>/`.
2. Add a class that conforms to `NotchModule`:

```swift
@MainActor
final class ClockModule: NotchModule {
    static let descriptor = ModuleDescriptor(
        id: "clock",                 // stable; used as the storage key
        title: "Clock",
        systemImage: "clock",
        summary: "Shows the time."
    )

    private let model: ClockViewModel

    init(context: ModuleContext) {
        model = ClockViewModel(context: context)
    }

    func activate() { model.start() }      // start timers and observers here
    func deactivate() { model.stop() }     // stop ALL of them here

    func makeExpandedView() -> AnyView { AnyView(ClockView(model: model)) }
    // Optional: func makeSettingsView() -> AnyView?
}
```

3. Register it in `ModuleCore/ModuleRegistry.swift`:

```swift
public static let all: [any NotchModule.Type] = [
    PlaceholderModule.self,
    ClockModule.self,
]
```

4. To show something in the collapsed strip, call this from `activate()` or later (pass `nil` to remove it):

```swift
context.setLiveActivity(
    LiveActivity(id: context.moduleID) {
        Image(systemName: "clock")
    } trailing: {
        Text("12:30")
    }
)
```

5. Use `context.scheduler` for anything time-based and keep the returned task so `deactivate()` can cancel it.
6. If the module needs a permission, list it in the descriptor and request it in `activate()`, which runs only once the user has enabled the module. Show a clear state in the view if it is refused.
7. Put the logic in a view model and test it with `ManualScheduler` and a throwaway `UserDefaults` suite; `PlaceholderViewModelTests` is the smallest example.

## Keyboard shortcuts

All of these can be changed or cleared in Settings → Shortcuts, and work in every app.

| Shortcut | Action |
|---|---|
| ⌃⌥← / ⌃⌥→ | Move between the left half, normal size and right half; past the edge goes to the next display |
| ⌃⌥↑ | One step up: bottom quarter, half, top quarter, full size (never full screen) |
| ⌃⌥↓ | One step down: full size, normal size, minimised; or half, bottom quarter, minimised. ⌃⌥↑ straight after brings the window back |
| ⌃⌥U, I, J, K | Top left, top right, bottom left, bottom right corner |
| ⌃⌥⇧← / ⌃⌥⇧→ | Move the window to the previous / next display |
| ⌃⇥ / ⌃⇧⇥ | Hold ⌃ and tap ⇥ to pick a window on this desktop, last used first; let go to switch. ↩ adds the highlighted window to the current Stage Manager group, esc cancels. Takes ⌃⇥ from apps that use it for tabs; change it in Settings > Shortcuts |
| ⌃⌥/ | Cheat sheet of every shortcut in effect (also in the menu bar menu) |
| ⌘⇧V | Clipboard history: type to search, arrows and Return or ⌘1–9 to paste |

A module offers a shortcut with `context.addHotkey(_:handler:)` in `activate()` and releases them with `context.removeHotkeys()` in `deactivate()`.

## Browsing Spotify

Browse opens Spotify's own web player in a drop-down under the notch. This is the one place Perch loads a website, and only when it is opened. Signing in happens on Spotify's page; WebKit keeps the session in Perch's own storage and Perch does not read it. When the page itself plays music, a small script tells Perch the song, cover, position and shuffle state, so the strip, panel and buttons work without the Spotify app. Only Spotify and the sign-in pages it offers load there; other links open in the default browser. The page is released ten minutes after closing unless it is playing. "Open in app" shows the desktop app's window instead, and Apple Music always does.

## Clipboard privacy

The history stays on this Mac, in `~/Library/Application Support/Perch/Modules/clipboard`, unencrypted, readable by your user only and left out of backups. Contents an app marks as private and anything copied from known password managers are not read. A setting keeps the history in memory only.

## Known limits

- Stage Manager has no API for its groups. Perch finds a window's thumbnail through Accessibility and Shift-clicks it, so adding to a group needs the strip to be visible and could break in a macOS update.
- The waveform follows fixed patterns, not the sound. Following the sound would need permission to record the Mac's audio.
- On a MacBook with a Dynamic Island, macOS shows the playing song in the same spot. Turn it off in System Settings → Menu Bar → Live Activities → Now Playing.
- Not notarized. Without the local signing identity, macOS may ask again for a permission after a rebuild.
- Clipboard history keeps plain text, links, images and files; text formatting is not kept.
- Moving a window to another desktop (Space) has no public API and is not offered.
- Checked on one Apple Silicon MacBook with a notch. The simulated notch, external displays and Intel are covered by unit tests only. Settings → Appearance can force the simulated notch.
- "Hide from screenshots and recordings" uses the public window sharing setting, which newer system capture tools may not fully honour.
