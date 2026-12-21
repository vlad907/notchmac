# Plan: Perch — architecture and Milestone 1 (shell and module contract)

**Source PRD**: `.claude/prds/perch.prd.md`
**Selected Milestone**: 1 — Shell and module contract
**Complexity**: Large

## Summary
Build the Perch shell: a menu bar agent that shows a notch-shaped, non-activating panel on each chosen display, expands and collapses with a spring, hosts modules through one `NotchModule` contract, and has a settings window to enable, disable and reorder them. One placeholder module proves the contract end to end. No real module is built in this milestone.

## Findings on this Mac (checked 2026-12-20)
| Finding | Consequence |
|---|---|
| Full Xcode is **not installed**; only Command Line Tools (Swift 6.3.3). `xcodebuild` is unavailable | The brief asks for an Xcode project, which I cannot build or verify here. Decision needed, see "Build system" |
| No code-signing identity | Builds are ad-hoc signed. Fine for personal use; notarization is impossible without a paid Developer ID. macOS may re-ask for Calendar, Reminders and Automation permission after a rebuild, because the ad-hoc signature changes |
| macOS 27.2, Apple Silicon, built-in notched display only | Notch path is testable here. The simulated notch (external display) and Intel are testable only by forcing them in a debug setting, not on real hardware |
| The project folder sits inside a git repository rooted at the home directory | Create a separate repository inside `macnotch-clone` before the first commit so Perch history stays out of the home-directory repo |
| Folder is empty | No existing patterns to mirror |

## Build system (decision)
**Recommended: Swift package now, Xcode project optional later.**
- A `Package.swift` with a library (`PerchKit`) and a thin executable (`Perch`), built with `swift build`, tested with `swift test` (Swift Testing, which ships with the Command Line Tools), and wrapped into `Perch.app` by a small script that adds `Info.plist` (`LSUIElement` for no Dock icon) and ad-hoc signs it.
- Works today with no install. Xcode opens a `Package.swift` directly, so nothing is lost if Xcode is installed later; a real `.xcodeproj` can then be added in one step.
- Alternative: install Xcode from the App Store first (large download, the user must do it), then use a conventional `.xcodeproj`. Cleaner signing and asset catalogs, but blocks all work until installed.
- Language mode Swift 5 with `@MainActor` on UI types; tools version 5.10; deployment target macOS 14. No third-party dependencies.

## Architecture (whole app)

### Layers
```
Perch (executable)          AppDelegate, status item, wiring only
└─ PerchKit (library)
   ├─ Shell        panel, per-screen controllers, geometry, shape, root view, hover/expand state
   ├─ ModuleCore   NotchModule contract, registry, enable/order store, live-activity rotation, permissions
   ├─ Settings     settings store and settings window
   ├─ Modules/*    one folder per module; depends on ModuleCore only, never on another module or on Shell
   └─ Support      launch at login, logging, design tokens
```
Rule: a module never imports or references another module. Everything a module needs from the app arrives through `ModuleContext`.

### Module contract
```swift
@MainActor
public protocol NotchModule: AnyObject {
    static var descriptor: ModuleDescriptor { get }   // id, title, SF Symbol, permissions needed, uses network
    init(context: ModuleContext)
    func activate()      // start observers/timers; called when enabled
    func deactivate()    // stop ALL work; called when disabled or at quit
    func makeExpandedView() -> AnyView
    var liveActivity: LiveActivity? { get }            // nil = nothing to show in the strip; observable
    func makeSettingsView() -> AnyView?                // nil = no settings pane
}
```
- `ModuleRegistry.all` is the single list of module types. Adding a module is one line there plus its folder.
- A module instance exists **only while enabled**. Disabling calls `deactivate()` and releases the instance, which is how "no leftover background work" is guaranteed and tested.
- `LiveActivity` carries a compact view, a priority and an optional expiry, so a later HUD or notification can pre-empt the rotation briefly.
- `ModuleContext` gives a module its own `UserDefaults` namespace, its own storage folder under Application Support, a clock, and a permission requester. Injected, so module logic is unit-testable.

### Extension points reserved for later releases (designed now, not built)
| Future need | Hook |
|---|---|
| Shelf, Drop actions | Optional `DropReceiving` protocol; the shell owns the drag target and forwards drops to modules that adopt it |
| Volume/brightness HUD, notifications, Bluetooth notices | `LiveActivity.priority` and expiry; transient items jump the rotation |
| Module windows | Optional `makeWindowView()`; shell owns the window lifecycle |
| Dashboard widgets | Optional `makeWidgetView(size:)` |
| Weather, code hosting, translation | `descriptor.usesNetwork`; shown in settings, off by default |
| Window snap, global shortcuts | `descriptor.permissions` includes Accessibility; requested only on enable |
| Private-API features (Release 4) | Kept behind a module's own adapter protocol so the public-API build compiles without them |

### Shell behaviour
- **Panel**: borderless, non-activating `NSPanel`, one per chosen screen, above the menu bar level; joins all Spaces and full-screen Spaces; no shadow; excluded from window cycling. `becomesKeyOnlyIfNeeded` so it takes keyboard focus only when a text field is clicked.
- **Geometry**: a pure function from screen metrics (frame, top safe-area inset, the two auxiliary top areas beside the notch) to the notch rectangle. No notch reported means a simulated notch of standard proportions, top centre. All public `NSScreen` API.
- **Shape**: flat top flush with the screen edge, concave top corners, rounded bottom corners; one animatable shape used for both states.
- **State**: `NotchViewModel` holds collapsed/expanded, selected module and the current live activity. Hover enters after a short dwell, leaves after a short grace period (prevents flicker); click toggles. A spring animates size; the panel frame grows before expanding and shrinks after collapsing so clicks pass through everywhere outside the visible shape.
- **Screens**: `ScreenManager` rebuilds panels when displays change and applies the "which displays" setting.
- **Strip rotation**: `LiveActivityRotator` cycles enabled modules' live activities. Its timer exists only when two or more are present; with none, the strip is empty and nothing runs.
- **Screen capture**: the setting toggles the window's sharing type. To be verified on macOS 27 in Task 9; labelled "best effort" if capture still shows it.
- **Launch at Login**: `SMAppService.mainApp` (public API).

### Persistence
`UserDefaults` for settings and module order/enabled state; per-module folders in `~/Library/Application Support/Perch/` for anything larger. Nothing leaves the Mac.

### Visual identity
Perch's own look is defined in a `DesignTokens` file (colours, radii, spacing, type, spring parameters) before any module UI exists. Not derived from the reference product's screenshots.

## Patterns to Mirror
| Category | Source | Pattern |
|---|---|---|
| Naming | none (empty repo) | Swift API Design Guidelines; one type per file; module folders named after the module |
| Errors | none | Typed `Error` enums per module; failures surface as a visible module state, never a crash or silent blank |
| Logging | none | `os.Logger`, subsystem `app.perch`, one category per module; no file or network logging |
| Data access | none | All storage reached through `ModuleContext`; no direct `UserDefaults.standard` in modules |
| Tests | none | Swift Testing in `Tests/PerchKitTests`, one file per unit, injected clock and defaults |

## Files to Change
| File | Action | Why |
|---|---|---|
| `Package.swift` | CREATE | Library, executable and test targets |
| `Sources/Perch/main.swift` | CREATE | App entry, delegate, status item, wiring |
| `Sources/PerchKit/ModuleCore/NotchModule.swift` | CREATE | Contract, `ModuleDescriptor`, `LiveActivity`, `ModuleContext` |
| `Sources/PerchKit/ModuleCore/ModuleRegistry.swift` | CREATE | Single registration point |
| `Sources/PerchKit/ModuleCore/ModuleStore.swift` | CREATE | Enabled set, order, default module; activates and deactivates instances |
| `Sources/PerchKit/ModuleCore/LiveActivityRotator.swift` | CREATE | Strip rotation with priority |
| `Sources/PerchKit/Shell/NotchGeometry.swift` | CREATE | Pure notch rectangle maths |
| `Sources/PerchKit/Shell/NotchShape.swift` | CREATE | Animatable notch outline |
| `Sources/PerchKit/Shell/NotchPanel.swift` | CREATE | Panel configuration and focus rules |
| `Sources/PerchKit/Shell/NotchWindowController.swift` | CREATE | One panel per screen, frame management, hover tracking |
| `Sources/PerchKit/Shell/ScreenManager.swift` | CREATE | Display changes and display selection |
| `Sources/PerchKit/Shell/NotchViewModel.swift` | CREATE | Collapsed/expanded state machine |
| `Sources/PerchKit/Shell/NotchRootView.swift` | CREATE | Strip, expanded panel, module tabs |
| `Sources/PerchKit/Settings/SettingsStore.swift` | CREATE | Typed settings over `UserDefaults` |
| `Sources/PerchKit/Settings/SettingsView.swift` | CREATE | General, Modules, Appearance, Displays panes |
| `Sources/PerchKit/Settings/SettingsWindowController.swift` | CREATE | Regular window that can take focus |
| `Sources/PerchKit/Modules/Placeholder/PlaceholderModule.swift` | CREATE | Proves the contract; removed in Milestone 8 |
| `Sources/PerchKit/Support/DesignTokens.swift` | CREATE | Perch's visual language |
| `Sources/PerchKit/Support/LoginItem.swift` | CREATE | Launch at Login |
| `Tests/PerchKitTests/*.swift` | CREATE | Geometry, store, rotator, view model, lifecycle tests |
| `Support/Info.plist` | CREATE | Bundle identity, `LSUIElement` |
| `Scripts/bundle.sh` | CREATE | Build, assemble `Perch.app`, ad-hoc sign |
| `README.md` | CREATE | Build steps, architecture, how to add a module (grown each milestone) |
| `.gitignore` | CREATE | Build output |
| `.claude/prds/perch.prd.md` | UPDATE | Milestone 1 status and plan link |

## Tasks
### Task 1: Project skeleton
- **Action**: Create a separate git repository in the project folder. Add `Package.swift`, an empty `PerchKit`, a `Perch` executable that only shows a status item with Quit, `Info.plist`, `bundle.sh`, `.gitignore`, one trivial test.
- **Validate**: `swift build && swift test`; `Scripts/bundle.sh && open build/Perch.app` shows a menu bar icon and no Dock icon. This also proves Swift Testing works without Xcode.

### Task 2: Notch geometry (test first)
- **Action**: `NotchGeometry` as a pure function over a plain `ScreenMetrics` value. Tests: notched display, notchless display, external display with offset origin, very narrow screen.
- **Validate**: `swift test --filter NotchGeometry`

### Task 3: Panel on screen
- **Action**: `NotchPanel`, `NotchShape`, `NotchWindowController`, `ScreenManager`. Draw a black collapsed notch over the hardware notch on every screen; debug flag to force the simulated notch.
- **Validate**: Run; the shape lines up with the hardware notch, stays put across Spaces and over a full-screen app, does not appear in the app switcher, and clicking it does not deactivate the frontmost app.

### Task 4: Expand and collapse (test first)
- **Action**: `NotchViewModel` state machine with injected clock (hover dwell, exit grace, click toggle). Wire tracking area and spring animation; manage the panel frame around the animation.
- **Validate**: `swift test --filter NotchViewModel`; manually: hover expands, leaving collapses, no flicker at the edge, clicks beside the notch reach the app underneath.

### Task 5: Module contract and store (test first)
- **Action**: `NotchModule`, `ModuleDescriptor`, `LiveActivity`, `ModuleContext`, `ModuleRegistry`, `ModuleStore`. Tests with fake modules: enabling activates, disabling deactivates and releases the instance, order and default persist, unknown saved ids are ignored.
- **Validate**: `swift test --filter ModuleStore`

### Task 6: Design tokens and root view
- **Action**: `DesignTokens`; `NotchRootView` with collapsed strip and expanded panel with module tabs driven by the store.
- **Validate**: Run; tabs reflect the registry, the default module opens first.

### Task 7: Live-activity rotation (test first)
- **Action**: `LiveActivityRotator`. Tests: none means no timer, one means no timer, two or more rotate, higher priority pre-empts then expires, disabling a module removes its activity.
- **Validate**: `swift test --filter LiveActivityRotator`

### Task 8: Placeholder module
- **Action**: A module with an expanded view, a live activity and a settings view; registered in the registry.
- **Validate**: Run; it appears as a tab and in the strip; disabling it removes both.

### Task 9: Settings window
- **Action**: `SettingsStore`, settings window with General (Launch at Login, hide from capture), Modules (enable, disable, drag to reorder, default), Appearance, Displays. Opened from the status item and by right-clicking the notch.
- **Validate**: Run; every setting takes effect immediately and survives relaunch. Take a screenshot with "hide from capture" on and record the result (works or best effort).

### Task 10: Idle check and README
- **Action**: Measure idle CPU with the placeholder enabled and disabled. Write the README (build, architecture, adding a module). Mark Milestone 1 complete in the PRD.
- **Validate**: Idle CPU under 1% over 10 minutes; a reader can add a module from the README alone.

## Validation
```bash
swift build
swift test
Scripts/bundle.sh
open build/Perch.app
```
Manual pass after each task: the app launches, the notch is visible and aligned, expand and collapse work, the frontmost app keeps focus.

## Risks
| Risk | Likelihood | Mitigation |
|---|---|---|
| Swift Testing or a universal (Intel + Apple Silicon) build does not work with Command Line Tools alone | Medium | Task 1 proves testing immediately. If a universal build fails, build each architecture separately and join them; if that also fails, ship Apple Silicon only until Xcode is installed, and say so |
| Panel does not stay above another app's full-screen Space on macOS 27 | Medium | Verified in Task 3, before any module work |
| Click-through around the notch is unreliable | Medium | Frame-resizing approach in Task 4; fallback is toggling mouse-event handling from pointer position |
| Hide from screen capture not honoured on macOS 27 | Medium | Tested in Task 9; relabelled "best effort" if so |
| Launch at Login behaves inconsistently for an ad-hoc signed app | Medium | Tested in Task 9; fallback is a user LaunchAgent, which is also public and local |
| Ad-hoc signature changes on every build, so later permission prompts repeat | High | Accept during development; optional stable self-signed certificate if it becomes annoying |
| Intel and external-display behaviour unverified on real hardware | Certain | Covered by geometry unit tests and the forced simulated-notch flag; stated as untested in the README |

## Acceptance
- [ ] All tasks complete
- [ ] Validation passes
- [ ] Patterns mirrored, not reinvented (none existed; the conventions above are established by this milestone)
- [ ] App is runnable after every task
