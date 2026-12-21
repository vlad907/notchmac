import Foundation
import SwiftUI
import Testing
@testable import PerchKit

/// A module that records its lifecycle so tests can assert on it.
@MainActor
class FakeModule: NotchModule {
    class var descriptor: ModuleDescriptor {
        ModuleDescriptor(id: "fake", title: "Fake", systemImage: "circle", summary: "")
    }

    static var log: [String] = []

    let context: ModuleContext

    required init(context: ModuleContext) {
        self.context = context
        FakeModule.log.append("init:\(context.moduleID)")
    }

    func activate() {
        FakeModule.log.append("activate:\(context.moduleID)")
        context.setLiveActivity(
            LiveActivity(id: context.moduleID) { EmptyView() } trailing: { EmptyView() }
        )
    }

    func deactivate() {
        FakeModule.log.append("deactivate:\(context.moduleID)")
    }

    func makeExpandedView() -> AnyView { AnyView(EmptyView()) }
}

final class AlphaModule: FakeModule {
    override class var descriptor: ModuleDescriptor {
        ModuleDescriptor(id: "alpha", title: "Alpha", systemImage: "a.circle", summary: "")
    }
}

final class BetaModule: FakeModule {
    override class var descriptor: ModuleDescriptor {
        ModuleDescriptor(id: "beta", title: "Beta", systemImage: "b.circle", summary: "")
    }
}

final class GammaModule: FakeModule {
    override class var descriptor: ModuleDescriptor {
        ModuleDescriptor(id: "gamma", title: "Gamma", systemImage: "c.circle", summary: "", enabledByDefault: false)
    }
}

@MainActor
@Suite(.serialized) struct ModuleStoreTests {
    private let suiteName = "perch.tests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let scheduler = ManualScheduler()
    private let allTypes: [any NotchModule.Type] = [AlphaModule.self, BetaModule.self, GammaModule.self]

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        FakeModule.log = []
    }

    private func makeStore(types: [any NotchModule.Type]? = nil) -> ModuleStore {
        ModuleStore(
            types: types ?? allTypes,
            defaults: defaults,
            scheduler: scheduler,
            storageRoot: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(suiteName)
        )
    }

    @Test func freshInstallFollowsRegistryOrderAndDefaults() {
        let store = makeStore()
        #expect(store.order == ["alpha", "beta", "gamma"])
        #expect(store.enabledIDs == ["alpha", "beta"])
        #expect(store.defaultModuleID == "alpha")
    }

    @Test func nothingRunsBeforeStart() {
        _ = makeStore()
        #expect(FakeModule.log.isEmpty)
    }

    @Test func startActivatesOnlyEnabledModules() {
        let store = makeStore()
        store.start()
        #expect(FakeModule.log == ["init:alpha", "activate:alpha", "init:beta", "activate:beta"])
        #expect(store.instance(for: "gamma") == nil)
    }

    @Test func disablingDeactivatesAndReleasesTheInstance() {
        let store = makeStore()
        store.start()
        weak var instance = store.instance(for: "alpha")
        #expect(instance != nil)

        store.setEnabled("alpha", false)

        #expect(FakeModule.log.last == "deactivate:alpha")
        #expect(instance == nil)
        #expect(store.instance(for: "alpha") == nil)
        #expect(!store.isEnabled("alpha"))
    }

    @Test func enablingAfterStartActivatesImmediately() {
        let store = makeStore()
        store.start()
        FakeModule.log = []
        store.setEnabled("gamma", true)
        #expect(FakeModule.log == ["init:gamma", "activate:gamma"])
        #expect(store.enabledOrder == ["alpha", "beta", "gamma"])
    }

    @Test func enablingBeforeStartDoesNotCreateAnInstance() {
        let store = makeStore()
        store.setEnabled("gamma", true)
        #expect(FakeModule.log.isEmpty)
        #expect(store.instance(for: "gamma") == nil)
    }

    @Test func shutdownDeactivatesEverything() {
        let store = makeStore()
        store.start()
        FakeModule.log = []
        store.shutdown()
        #expect(Set(FakeModule.log) == ["deactivate:alpha", "deactivate:beta"])
        #expect(store.instance(for: "alpha") == nil)
        #expect(store.instance(for: "beta") == nil)
    }

    @Test func liveActivitiesAreForwardedAndClearedOnDisable() {
        let store = makeStore()
        var events: [String] = []
        store.liveActivityHandler = { id, activity in
            events.append("\(id):\(activity == nil ? "nil" : "set")")
        }
        store.start()
        #expect(events == ["alpha:set", "beta:set"])

        store.setEnabled("beta", false)
        #expect(events.last == "beta:nil")
    }

    @Test func aDisabledModuleCanNoLongerPostLiveActivities() {
        let store = makeStore()
        store.start()
        let context = (store.instance(for: "alpha") as? FakeModule)?.context
        store.setEnabled("alpha", false)

        var events = 0
        store.liveActivityHandler = { _, _ in events += 1 }
        context?.setLiveActivity(LiveActivity(id: "alpha") { EmptyView() } trailing: { EmptyView() })
        #expect(events == 0)
    }

    @Test func orderEnabledStateAndDefaultPersist() {
        let first = makeStore()
        first.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        first.setEnabled("gamma", true)
        first.setEnabled("beta", false)
        first.setDefault("gamma")

        let second = makeStore()
        #expect(second.order == ["beta", "gamma", "alpha"])
        #expect(second.enabledIDs == ["alpha", "gamma"])
        #expect(second.defaultModuleID == "gamma")
    }

    @Test func removedModulesAreDroppedAndNewOnesAppended() {
        defaults.set(["ghost", "beta", "beta"], forKey: ModuleStore.Key.order)
        let store = makeStore()
        #expect(store.order == ["beta", "alpha", "gamma"])
    }

    @Test func duplicateRegistrationsAreIgnored() {
        let store = makeStore(types: [AlphaModule.self, AlphaModule.self, BetaModule.self])
        #expect(store.order == ["alpha", "beta"])
    }

    @Test func defaultFallsBackWhenItsModuleIsDisabled() {
        let store = makeStore()
        store.setDefault("beta")
        store.setEnabled("beta", false)
        #expect(store.defaultModuleID == "alpha")

        store.setEnabled("alpha", false)
        #expect(store.defaultModuleID == nil)

        store.setEnabled("gamma", true)
        #expect(store.defaultModuleID == "gamma")
    }

    @Test func aDisabledModuleCannotBeTheDefault() {
        let store = makeStore()
        store.setDefault("gamma")
        #expect(store.defaultModuleID == "alpha")
    }

    @Test func moveMatchesListReorderingSemantics() {
        let store = makeStore()
        store.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(store.order == ["gamma", "alpha", "beta"])
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        #expect(store.order == ["alpha", "gamma", "beta"])
        store.move(fromOffsets: IndexSet(integer: 9), toOffset: 0)
        #expect(store.order == ["alpha", "gamma", "beta"])
    }

    @Test func moduleDefaultsAreNamespacedPerModule() {
        let store = makeStore()
        store.start()
        let alpha = (store.instance(for: "alpha") as? FakeModule)?.context
        let beta = (store.instance(for: "beta") as? FakeModule)?.context
        alpha?.defaults.set(true, for: "flag")

        #expect(alpha?.defaults.bool("flag", default: false) == true)
        #expect(beta?.defaults.bool("flag", default: false) == false)
        #expect(defaults.object(forKey: "module.alpha.flag") as? Bool == true)
    }
}
