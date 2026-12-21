import Foundation
import Testing
@testable import PerchKit

@MainActor
@Suite struct PlaceholderViewModelTests {
    private let suiteName = "perch.tests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let recorder = Recorder()

    @MainActor
    final class Recorder {
        var posts: [Bool] = []
    }

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeModel() -> PlaceholderViewModel {
        let recorder = recorder
        let context = ModuleContext(
            moduleID: "welcome",
            defaults: defaults,
            storageDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            scheduler: ManualScheduler(),
            liveActivitySink: { recorder.posts.append($0 != nil) }
        )
        return PlaceholderViewModel(context: context)
    }

    @Test func postsNothingUntilStarted() {
        let model = makeModel()
        model.label = "Hi"
        #expect(recorder.posts.isEmpty)
    }

    @Test func startShowsTheActivityAndStopRemovesIt() {
        let model = makeModel()
        model.start()
        #expect(recorder.posts == [true])
        model.stop()
        #expect(recorder.posts == [true, false])
    }

    @Test func turningTheStripOffRemovesTheActivity() {
        let model = makeModel()
        model.start()
        model.showsInStrip = false
        #expect(recorder.posts.last == false)
    }

    @Test func settingsPersistAcrossInstances() {
        let first = makeModel()
        first.showsInStrip = false
        first.label = "Perched"

        let second = makeModel()
        #expect(second.showsInStrip == false)
        #expect(second.label == "Perched")
    }
}
