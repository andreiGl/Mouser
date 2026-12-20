import AppKit
import XCTest
@testable import MouserAppSupport

@MainActor
final class StartupSettingsTests: XCTestCase {
    private func button(named title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title {
            return button
        }
        for child in view.subviews {
            if let match = button(named: title, in: child) {
                return match
            }
        }
        return nil
    }

    private func visibleInstructions(in view: NSView) -> String {
        let ownText = (view as? NSTextField).flatMap { $0.isHidden ? nil : $0.stringValue } ?? ""
        return ([ownText] + view.subviews.map { visibleInstructions(in: $0) })
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func expectedStartupURL() -> String {
        if #available(macOS 13.0, *) {
            return "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        }
        return "x-apple.systempreferences:com.apple.preferences.users?LoginItems"
    }

    func testLaunchAtStartupOpensCorrectSettingsWithoutEngineOrPermissionChanges() throws {
        let harness = PopoverHarness()
        let button = try XCTUnwrap(
            button(named: "Launch at Startup...", in: harness.controller.view),
            "Status must expose a Launch at Startup action"
        )
        XCTAssertTrue(button.target === harness.controller)
        XCTAssertEqual(button.action, #selector(MouserAppController.openStartupSettings))
        XCTAssertFalse(button.refusesFirstResponder)
        XCTAssertNotNil(button.accessibilityHelp())
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)

        button.performClick(nil)

        XCTAssertEqual(harness.urlOpener.openedURLs.map(\.absoluteString), [expectedStartupURL()])
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.engine.restoreCount, 0)
        XCTAssertEqual(harness.engine.reconcileCount, 0)
    }

    func testLaunchAtStartupFailureShowsManualInstructionsWithoutChangingPrivacyInstructions() throws {
        let harness = PopoverHarness()
        let button = try XCTUnwrap(button(named: "Launch at Startup...", in: harness.controller.view))
        harness.urlOpener.result = false
        let oldHeight = harness.controller.preferredContentSize.height

        button.performClick(nil)
        harness.controller.view.layoutSubtreeIfNeeded()

        let instructions = visibleInstructions(in: harness.controller.view)
        XCTAssertTrue(instructions.contains("Login Items"))
        XCTAssertTrue(instructions.contains("Add Mouser"))
        XCTAssertGreaterThan(harness.controller.preferredContentSize.height, oldHeight)
        let failureLabel = harness.controller.startupSettingsFailureLabel
        XCTAssertEqual(failureLabel.maximumNumberOfLines, 0)
        XCTAssertEqual(failureLabel.lineBreakMode, .byWordWrapping)
        XCTAssertGreaterThan(failureLabel.preferredMaxLayoutWidth, 0)
        XCTAssertLessThanOrEqual(failureLabel.preferredMaxLayoutWidth, 380)
        let insets = failureLabel.alignmentRectInsets
        let textBounds = NSRect(
            x: failureLabel.bounds.minX + insets.left,
            y: failureLabel.bounds.minY + insets.bottom,
            width: failureLabel.bounds.width - insets.left - insets.right,
            height: failureLabel.bounds.height - insets.top - insets.bottom
        )
        let boundsInStatus = failureLabel.convert(textBounds, to: harness.controller.statusView)
        XCTAssertGreaterThanOrEqual(boundsInStatus.minX, harness.controller.statusView.bounds.minX)
        XCTAssertLessThanOrEqual(boundsInStatus.maxX, harness.controller.statusView.bounds.maxX)
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertNil(harness.controllerHarness.menuBarView.privacySettingsFailureText)
    }

    func testStartupRouteHasNativeDestinationsForMacOS12AndNewerVersions() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/MouserAppSupport/MouserAppSupport.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("#available(macOS 13.0, *)"))
        XCTAssertTrue(source.contains("com.apple.LoginItems-Settings.extension"))
        XCTAssertTrue(source.contains("com.apple.preferences.users?LoginItems"))
    }
}
