/// The one place modules are registered. To add a module, create its folder
/// under `Modules/` and add its type to this list. Order here is the default
/// order for a fresh install; the user can reorder in Settings.
@MainActor
public enum ModuleRegistry {
    public static let all: [any NotchModule.Type] = [
        MediaModule.self,
        WindowSnapModule.self,
        ClipboardModule.self,
        PomodoroModule.self,
        PlaceholderModule.self,
    ]
}
