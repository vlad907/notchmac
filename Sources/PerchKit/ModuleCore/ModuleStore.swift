import Combine
import Foundation

/// Which modules are enabled, in what order, and which opens by default.
/// Owns the module instances: a module is alive exactly while it is enabled.
@MainActor
public final class ModuleStore: ObservableObject {
    enum Key {
        static let order = "modules.order"
        static let enabled = "modules.enabled"
        static let defaultID = "modules.default"
    }

    /// Every registered module id, in display order.
    @Published public private(set) var order: [String]
    @Published public private(set) var enabledIDs: Set<String>
    @Published public private(set) var defaultModuleID: String?

    /// Receives each module's live activity (or `nil` when it has none).
    public var liveActivityHandler: ((String, LiveActivity?) -> Void)?
    /// The shell's overlay presenter, handed to each module through its context.
    public weak var overlayPresenter: NotchOverlayPresenting?
    /// Global shortcuts, handed to each module through its context.
    public var hotkeys: HotkeyCenter?

    private let types: [String: any NotchModule.Type]
    private let defaults: UserDefaults
    private let scheduler: Scheduling
    private let storageRoot: URL
    private var instances: [String: any NotchModule] = [:]
    private var isStarted = false

    public init(
        types: [any NotchModule.Type],
        defaults: UserDefaults = .standard,
        scheduler: Scheduling,
        storageRoot: URL
    ) {
        var typeMap: [String: any NotchModule.Type] = [:]
        var registered: [String] = []
        for type in types {
            let id = type.descriptor.id
            guard typeMap[id] == nil else { continue }
            typeMap[id] = type
            registered.append(id)
        }

        // Saved order first (ignoring ids that no longer exist), then any
        // modules added since, in registry order.
        var known: [String] = []
        for id in defaults.stringArray(forKey: Key.order) ?? [] where typeMap[id] != nil && !known.contains(id) {
            known.append(id)
        }
        let order = known + registered.filter { !known.contains($0) }

        let flags = defaults.dictionary(forKey: Key.enabled) as? [String: Bool] ?? [:]
        let enabled = Set(registered.filter { id in
            flags[id] ?? (typeMap[id]?.descriptor.enabledByDefault ?? false)
        })

        self.types = typeMap
        self.defaults = defaults
        self.scheduler = scheduler
        self.storageRoot = storageRoot
        self.order = order
        self.enabledIDs = enabled
        self.defaultModuleID = Self.resolveDefault(
            saved: defaults.string(forKey: Key.defaultID),
            order: order,
            enabled: enabled
        )
    }

    // MARK: - Reading

    public var enabledOrder: [String] {
        order.filter(enabledIDs.contains)
    }

    public func descriptor(for id: String) -> ModuleDescriptor? {
        types[id]?.descriptor
    }

    public func isEnabled(_ id: String) -> Bool {
        enabledIDs.contains(id)
    }

    /// The live instance, or `nil` if the module is disabled or not started.
    public func instance(for id: String) -> (any NotchModule)? {
        instances[id]
    }

    // MARK: - Lifecycle

    /// Creates and activates every enabled module.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        enabledOrder.forEach(instantiate)
    }

    /// Deactivates and releases every module.
    public func shutdown() {
        guard isStarted else { return }
        Array(instances.keys).forEach(teardown)
        isStarted = false
    }

    // MARK: - Changing

    public func setEnabled(_ id: String, _ enabled: Bool) {
        guard types[id] != nil, enabled != enabledIDs.contains(id) else { return }

        if enabled {
            enabledIDs.insert(id)
            if isStarted { instantiate(id) }
        } else {
            if isStarted { teardown(id) }
            enabledIDs.remove(id)
        }

        defaultModuleID = Self.resolveDefault(saved: defaultModuleID, order: order, enabled: enabledIDs)
        persist()
    }

    public func setDefault(_ id: String) {
        guard enabledIDs.contains(id) else { return }
        defaultModuleID = id
        persist()
    }

    /// Reorders modules; same semantics as SwiftUI's `onMove`.
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let valid = source.filter { order.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let moving = valid.map { order[$0] }
        var remaining = order.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        let insertAt = destination - valid.filter { $0 < destination }.count
        remaining.insert(contentsOf: moving, at: max(0, min(insertAt, remaining.count)))
        order = remaining
        persist()
    }

    // MARK: - Private

    private func instantiate(_ id: String) {
        guard instances[id] == nil, let type = types[id] else { return }
        let context = ModuleContext(
            moduleID: id,
            defaults: defaults,
            storageDirectory: storageRoot.appendingPathComponent(id, isDirectory: true),
            scheduler: scheduler,
            overlays: overlayPresenter,
            hotkeys: hotkeys,
            liveActivitySink: { [weak self] activity in
                // Ignore anything a module posts after it has been disabled.
                guard let self, self.instances[id] != nil else { return }
                self.liveActivityHandler?(id, activity)
            }
        )
        let module = type.init(context: context)
        instances[id] = module
        module.activate()
    }

    private func teardown(_ id: String) {
        guard let module = instances[id] else { return }
        module.deactivate()
        instances[id] = nil
        liveActivityHandler?(id, nil)
        overlayPresenter?.dismissOverlay(id: id)
        hotkeys?.removeAll(moduleID: id)
    }

    private func persist() {
        defaults.set(order, forKey: Key.order)
        var flags: [String: Bool] = [:]
        for id in order { flags[id] = enabledIDs.contains(id) }
        defaults.set(flags, forKey: Key.enabled)
        defaults.set(defaultModuleID, forKey: Key.defaultID)
    }

    private static func resolveDefault(saved: String?, order: [String], enabled: Set<String>) -> String? {
        if let saved, enabled.contains(saved) { return saved }
        return order.first(where: enabled.contains)
    }
}
