import Testing
@testable import PerchKit

@Test func versionIsSet() {
    #expect(!PerchInfo.version.isEmpty)
}
