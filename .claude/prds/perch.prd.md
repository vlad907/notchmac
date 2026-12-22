# Perch

A modular productivity hub that lives in the notch area of the Mac screen.

**Reference product**: MacNotch (macnotch.io), reviewed 2026-12-20. The user's target is its feature breadth. Perch matches the *capabilities*; it does not reuse the reference's name, icon, artwork, screenshots, wording or exact layouts. Perch has its own name, visual language and module designs.

## Problem
The owner of a notch MacBook wants glanceable, always-available access to everyday utilities (media, calendar, tasks, timers, files, system state and more) without opening separate apps or filling the menu bar. The notch area is otherwise dead space. A commercial product already does this; the user wants their own, built to their taste and fully under their control.

## Evidence
- The user wants this tool for their own use ("I just want it") and pointed at an existing commercial product as "what I want".
- The reference product is sold (one-time and subscription) and is at version 2.x, which suggests the category has real demand. This is indirect evidence only.
- Assumption — that the user will actually use a notch hub day to day. Needs validation via two weeks of the user's own use of Release 1.

## Users
- **Primary**: the author, on their own Mac(s), macOS 14 or later, with or without a physical notch, including external displays.
- **Not for**: the general public. No licensing, trial, payments, store listing, support channel or localisation.

## Hypothesis
We believe **one modular hub in the notch, starting with six core modules and growing in releases toward the reference product's breadth**, will **replace scattered glances and quick actions across separate apps** for **the author**.
We'll know we're right when **the author keeps Release 1 running for two weeks and uses at least three modules on most days**. Later releases are only built if that holds.

## Success Metrics
| Metric | Target | How measured |
|---|---|---|
| Sustained daily use (Release 1) | Running 14 consecutive days; 3+ modules used on most days | Self-report after two weeks |
| Idle cost | Under 1% CPU when idle | Activity Monitor / Instruments, 10-minute idle window |
| Disabled modules do no work | Zero timers, observers or network use for a disabled module | Instruments check and review per module |
| Works with permissions denied | App launches and every non-dependent feature works with all permissions denied | Manual test pass |
| Privacy | Release 1 and 2: zero network connections. Release 3+: connections only from an enabled network module, only to the service it names | Network monitor during a full test session |
| Module logic is tested | Unit tests for each module's logic (Release 1: timer state machine, task sync mapping, shelf storage) | Test suite passes |

## Scope

### Platform (all releases)
- Native macOS app, macOS 14+, Apple Silicon and Intel, Swift and SwiftUI with AppKit where needed, no third-party dependencies unless clearly justified.
- Menu bar agent, no Dock icon, Launch at Login.
- Direct download, notarized, not sandboxed. Not a Mac App Store app.

### Release 1 — MVP (tests the hypothesis)
Shell
- A panel anchored top centre that blends with the physical notch; a simulated notch on screens without one.
- Collapsed strip (one live item) and expanded panel with module tabs. Expands on hover or click, collapses on mouse exit, spring animation.
- Never takes keyboard focus unless the user clicks into a text field.
- Visible across Spaces and over full-screen apps; the user chooses which displays show it.
- Settings, reachable from the menu bar icon and by right-clicking the notch: enable, disable and reorder modules; default module; appearance; hide from screenshots and recordings.
- Every module is independent, registered in one place, and leaves no background work when off. The collapsed strip rotates between live activities of enabled modules.

Modules
1. **Media** — title, artist, artwork, play/pause/next/previous for Apple Music and Spotify; animated bars when collapsed.
2. **Calendar** — today's and upcoming events, countdown to the next one.
3. **Tasks** — add, complete, delete; two-way sync with Reminders.
4. **Pomodoro** — configurable work and break lengths, progress ring, completion sound, remaining time when collapsed.
5. **Shelf** — drop files on the notch to stash them, drag them out later.
6. **System monitor** — live CPU, memory and disk usage.

Quality bar
- Each permission is requested only when its module is first enabled, with a short explanation; the app works with every permission denied.
- All data stays on the Mac; no analytics; no network calls.
- README covering build steps, architecture and how to add a module.
- The app is runnable after every milestone.

### Release 2 — local modules (no network, public APIs)
- **Notes** — quick scratchpad.
- **Day progress** — one timeline for today from events, reminders and tasks.
- **Screen time** — time per app and category from the frontmost app, stored locally.
- **Health** — break, water and mindful-minute rings; break, breathing and stretch prompts; eye-break reminder.
- **Dashboard** — configurable widget slots (launcher, day progress, screen time summary, quick toggles, sleep timer), with profiles and time-based switching.
- **Drop actions** — drop targets beyond the Shelf: AirDrop, zip, unzip, image convert, move, copy, open with, trash, eject.
- **Bluetooth** — connected devices with battery level, connect/disconnect notice, low-battery alert.
- **Module windows** — larger standalone windows for Calendar, Tasks and Notes.
- **Keyboard shortcuts** — snooze the notch, switch modules.
- Richer Calendar (search, reminders filters, month window) and Tasks (restore from trash, edit dates and notes).

### Release 3 — network modules (relaxes "no network" per module, opt-in)
- **Weather** — forecast from a free, key-less weather service; location or manual city.
- **Code hosting** — pull/merge requests awaiting review; issue tracker items.
- **Translation** — via a local or remote language model the user configures.
- **AI coding** — status of local coding-agent sessions with quick allow/deny.

### Release 4 — deep system integration (private APIs or elevated permissions; see Risks)
- **Media, all sources** — any app that reports to system Now Playing, including browsers.
- **Synced lyrics** and lyrics window.
- **Lock screen music** card.
- **Notifications** — view, clear and reply to other apps' notifications in the notch.
- **Volume and brightness HUD** replacement.
- **Window snap** — layout tiles in the notch when dragging a window to the top of the screen.

### Out of scope (all releases)
- The reference product's name, icon, artwork, screenshots, copy and exact layouts — Perch is an original design.
- Licensing, trials, subscriptions, payments, store or bundle distribution — personal tool.
- In-app support, feedback, reviews and community links — no audience to support.
- Multi-language interface — single user; English only unless asked.
- Onboarding flows, auto-update, crash reporting, analytics.
- Cloud sync of Perch data.

## Delivery Milestones
<!-- Business outcomes, not engineering tasks. /plan turns each into a plan. -->
<!-- Status: pending | in-progress | complete -->

| # | Milestone | Outcome | Status | Plan |
|---|---|---|---|---|
| 1 | Shell and module contract | Perch runs as a menu bar agent, shows a notch on every chosen display, expands and collapses, hosts a placeholder module; settings can enable, disable and reorder modules | complete | `.claude/plans/perch.plan.md` |
| 2 | Pomodoro | A focus timer runs from the notch, remaining time visible when collapsed | complete (off by default; user finds it low value) | — |
| 3 | System monitor | CPU, memory and disk usage visible at a glance | pending | — |
| 4 | Shelf | Files can be dropped on the notch and dragged out later, surviving a restart | pending | — |
| 5 | Calendar | Today's and upcoming events with a next-event countdown, or a clear fallback if access is denied | pending | — |
| 6 | Tasks | Tasks can be added, completed, deleted and stay in step with Reminders | pending | — |
| 7 | Media | Apple Music and Spotify playback shown and controllable from the notch | in-progress (built; awaiting on-screen check) | — |
| 8 | Release 1 polish and docs | Appearance options, hide from screen capture, Launch at Login, README, pass against every metric | pending | — |
| 9 | Two-week trial | The user runs Release 1 daily; hypothesis confirmed or scope rethought | pending | — |
| 10 | Release 2 | Local modules, one at a time, in an order the user picks | pending | — |
| 11 | Release 3 | Network modules, each opt-in | pending | — |
| 12 | Release 4 | Deep system integration, each item individually approved after its risk is validated | pending | — |

Order rationale: permission-free modules first so the shell is proven early; within Release 1, Media last because it carries the most platform risk. Anything needing the network, a private API or the Accessibility permission is held to later releases so the core is never blocked by it.

## Priority change (2026-12-20)
After trying Release 1 so far, the user named the features that matter most:
1. **Spotify integration** (the Media module) — built next, ahead of System monitor, Shelf, Calendar and Tasks.
2. **Window management** (window snap) — pulled forward from Release 4 to follow Media directly. It needs the Accessibility permission, which is a public API.

Window snap was built on 2026-12-20 (drag a window toward the notch for layout tiles, or pick a layout in the Windows tab); confirmed working by the user.

On 2026-12-21 the user asked for the Windows PowerToys features they miss. Global shortcuts, keyboard window snapping and clipboard history were built. Moving windows between desktops was left out: macOS has no public API for it.

Later that day, also at the user's request: the arrow shortcuts follow Windows step by step, and Browse opens Spotify's website in a drop-down under the notch. The latter relaxes the "no network calls" rule for that one feature, only while the user has opened it.

Also added at the user's request: stepping through windows (made for Stage Manager), a shortcut cheat sheet, and showing and controlling music the drop-down plays itself.

Pomodoro is kept but off by default. Remaining Release 1 modules (System monitor, Shelf, Calendar, Tasks) follow window management unless the user reorders again.

Spotify artwork is the one exception to "no network calls" in Release 1: Spotify exposes artwork only as a web address, so showing it is an opt-in setting, off by default, limited to Spotify's image hosts.

## Open Questions
- [ ] Is the phasing right, or should any Release 2 to 4 item be pulled into Release 1? (Each one delays the two-week trial.)
- [ ] Release 4 private APIs: is the user willing to accept features that may break on a macOS update? Decides whether all-source media, lock screen music and the HUD replacement are built at all.
- [ ] Lyrics: no licensed lyrics source is identified. TBD — needs validation via research into what a personal tool may lawfully use; may be dropped.
- [ ] Hide from screenshots and recordings: the public setting is honoured unevenly on newer macOS. TBD — needs a test on the user's macOS version; may be labelled "best effort".
- [ ] Tasks: sync with one chosen Reminders list or all lists? Needed before milestone 6.
- [ ] Tasks with Reminders access denied: local-only list (proposed) or module unavailable?
- [ ] Shelf: reference to the original file, or a copy? Needed before milestone 4.
- [ ] Hover-to-expand over full-screen apps and games: suppressible per app or by modifier key?
- [ ] Which Macs and displays does the user have for testing (notched, non-notched, external)?
- [ ] Release 3: which code hosts and which translation provider does the user actually use?

## Risks
| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| Scope is now roughly four times the original; the app is never "done" | High | High | Hard gate after Release 1: two weeks of real use before any later release starts. Every module ships alone and is independently switchable |
| System-wide Now Playing (all-source media, Release 4) needs the private MediaRemote API, which Apple restricted further in recent macOS | High | Medium | Release 1 uses only public routes (each player's scripting interface and playback-change notifications), limited to Apple Music and Spotify. All-source media is isolated behind the Media module and built only if the user accepts the fragility |
| Controlling Music and Spotify needs the Automation permission | Certain | Low | Ask on first enabling Media with an explanation; clear "not permitted" state if refused |
| Reading and replying to other apps' notifications has no public API | Certain | High | Release 4 only. Public alternative is limited: Perch can show its own notices and those of its modules. Full notification mirroring needs Accessibility scraping or private data access; validate feasibility before committing |
| Lock screen card needs private window-level APIs | Certain | Medium | Release 4 only; no public alternative exists. Build only with the user's explicit acceptance, or drop |
| Volume/brightness HUD replacement needs global key interception (Accessibility permission) and, for brightness, private display APIs | High | Medium | Public alternative: show a Perch HUD alongside the system one for volume only. Full replacement is Release 4 and opt-in |
| Window snap needs the Accessibility permission to move other apps' windows | Certain | Low | Public API; request the permission only when the module is enabled |
| Bluetooth battery levels for some devices are only exposed through undocumented system data | Medium | Low | Show battery where the public interface provides it; show "unknown" otherwise |
| Network modules break the "all data stays on the Mac" promise | Certain (Release 3) | Medium | Off by default, each names the one service it contacts, credentials kept in the Keychain, nothing sent beyond what the feature needs |
| The notch has no official "draw here" API; shape and position are inferred from public screen geometry | Medium | Medium | Public screen-geometry information only; simulated shape elsewhere; test on every display type the user owns |
| Showing over other apps' full-screen Spaces varies across macOS versions | Medium | Medium | Validate in milestone 1 before any module is built |
| Idle CPU target missed as modules accumulate | Medium | Medium | Measure after every milestone; prefer change notifications over polling; no work for hidden or disabled modules |
| Reminders two-way sync loses or duplicates tasks | Medium | High | Reminders is the single source of truth when access is granted; mapping covered by unit tests |
| Perch ends up looking like the reference product | Medium | Medium | Design Perch's visual language before milestone 1 UI work; no assets, copy or layouts taken from the reference; compare side by side at milestone 8 |
| A non-sandboxed build with private APIs can never go to the App Store | Certain | Low (not a goal) | Keep file access, scripting and every private call behind module boundaries so a clean public-API build stays possible |

---
*Status: DRAFT — requirements only. Implementation planning pending via /plan.*
