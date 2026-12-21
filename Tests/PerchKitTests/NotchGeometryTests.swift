import CoreGraphics
import Testing
@testable import PerchKit

@Suite struct NotchGeometryTests {
    private let notched = ScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        safeAreaTop: 38,
        topLeftAuxWidth: 663,
        topRightAuxWidth: 663,
        menuBarHeight: 38
    )

    private let external = ScreenMetrics(
        frame: CGRect(x: 1512, y: 200, width: 2560, height: 1440),
        safeAreaTop: 0,
        topLeftAuxWidth: nil,
        topRightAuxWidth: nil,
        menuBarHeight: 24
    )

    @Test func hardwareNotchUsesTheGapBetweenAuxiliaryAreas() {
        let layout = NotchGeometry.layout(for: notched)
        #expect(layout.hasHardwareNotch)
        #expect(layout.notchRect == CGRect(x: 663, y: 944, width: 186, height: 38))
    }

    @Test func notchlessDisplayGetsCentredSimulatedNotch() {
        let layout = NotchGeometry.layout(for: external)
        #expect(!layout.hasHardwareNotch)
        #expect(layout.notchRect.width == NotchGeometry.simulatedWidth)
        #expect(layout.notchRect.height == 24)
        #expect(layout.notchRect.midX == external.frame.midX)
        #expect(layout.notchRect.maxY == external.frame.maxY)
    }

    @Test func simulatedNotchCanBeForcedOnANotchedDisplay() {
        let layout = NotchGeometry.layout(for: notched, forceSimulated: true)
        #expect(!layout.hasHardwareNotch)
        #expect(layout.notchRect.width == NotchGeometry.simulatedWidth)
        #expect(layout.notchRect.height == 38)
        #expect(layout.notchRect.midX == notched.frame.midX)
    }

    @Test func hiddenMenuBarFallsBackToDefaultHeight() {
        var metrics = external
        metrics.menuBarHeight = 0
        let layout = NotchGeometry.layout(for: metrics)
        #expect(layout.notchRect.height == NotchGeometry.fallbackHeight)
    }

    @Test func narrowScreenLimitsSimulatedNotchWidth() {
        var metrics = external
        metrics.frame = CGRect(x: 0, y: 0, width: 300, height: 600)
        let layout = NotchGeometry.layout(for: metrics)
        #expect(layout.notchRect.width == 120)
    }

    @Test func inconsistentAuxiliaryAreasFallBackToSimulated() {
        var metrics = notched
        metrics.topLeftAuxWidth = 800
        metrics.topRightAuxWidth = 800
        let layout = NotchGeometry.layout(for: metrics)
        #expect(!layout.hasHardwareNotch)
    }

    @Test func collapsedSizeGrowsOnlyWithALiveActivity() {
        let notch = CGSize(width: 186, height: 38)
        let idle = NotchGeometry.collapsedSize(notch: notch, flare: 6, earWidth: 46, hasLiveActivity: false)
        let live = NotchGeometry.collapsedSize(notch: notch, flare: 6, earWidth: 46, hasLiveActivity: true)
        #expect(idle == CGSize(width: 198, height: 38))
        #expect(live == CGSize(width: 290, height: 38))
    }

    @Test func expandedSizeIsClampedToTheScreen() {
        let content = CGSize(width: 580, height: 190)
        let wide = NotchGeometry.expandedSize(screenWidth: 1512, notchHeight: 38, content: content, margin: 16)
        let narrow = NotchGeometry.expandedSize(screenWidth: 300, notchHeight: 24, content: content, margin: 16)
        #expect(wide == CGSize(width: 580, height: 228))
        #expect(narrow == CGSize(width: 268, height: 214))
    }

    @Test func panelFrameIsFlushWithTopAndCentredOnNotch() {
        let layout = NotchGeometry.layout(for: external)
        let frame = NotchGeometry.panelFrame(
            size: CGSize(width: 580, height: 214),
            layout: layout,
            screenFrame: external.frame
        )
        #expect(frame.maxY == external.frame.maxY)
        #expect(frame.midX == layout.notchRect.midX)
        #expect(frame.size == CGSize(width: 580, height: 214))
    }

    @Test func panelFrameStaysInsideTheScreenHorizontally() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let offCentre = NotchLayout(
            notchRect: CGRect(x: 20, y: 770, width: 100, height: 30),
            hasHardwareNotch: true
        )
        let frame = NotchGeometry.panelFrame(size: CGSize(width: 400, height: 200), layout: offCentre, screenFrame: screen)
        #expect(frame.minX == 0)
        #expect(frame.maxX <= screen.maxX)
    }
}
