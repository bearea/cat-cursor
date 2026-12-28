import AppKit
import XCTest
import CatCursorCore
@testable import CatCursor

final class MenuBarPopoverTests: XCTestCase {
    @MainActor
    func testSettingsAreSizedBeforePresentationAndCappedOnShortScreens() throws {
        _ = NSApplication.shared
        let suite = "MenuBarPopoverTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.soundEnabled = false
        settings.sizeScale = 0.75
        let view = MenuBarPopoverView(
            settings: settings, isAccessibilityTrusted: false,
            onTriggerClip: { _ in }, onOpenInspector: {}, onOpenAccessibility: {}, onQuit: {}
        )
        let popover = NSPopover()
        view.configurePopover(popover, visibleHeight: 862)
        let fullSize = popover.contentSize
        XCTAssertEqual(fullSize.width, 342)
        XCTAssertGreaterThan(fullSize.height, 600)
        XCTAssertLessThan(fullSize.height, 862)
        XCTAssertEqual(popover.contentViewController?.view.frame.size, fullSize)

        settings.language = .en
        settings.soundEnabled = true
        view.configurePopover(popover, visibleHeight: 620)
        let compactSize = popover.contentSize
        XCTAssertEqual(compactSize.width, fullSize.width)
        XCTAssertEqual(compactSize.height, 580)
        XCTAssertEqual(popover.contentViewController?.view.frame.size, compactSize)
    }
}
