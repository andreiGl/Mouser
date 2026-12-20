import AppKit
import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

@MainActor
final class AccessibilityContractTests: XCTestCase {
    func testOptionalCheckboxesWireActionsAndApplyCurrentState() throws {
        let enabled = SettingsHarness(
            settings: try appTestSettings(
                idleThreshold: 30,
                dailyPause: try appTestPause()
            )
        )

        enabled.controller.loadCurrentSettings()
        XCTAssertTrue(enabled.controller.idleThresholdField.isEnabled)
        XCTAssertTrue(enabled.controller.dailyStartField.isEnabled)
        XCTAssertTrue(enabled.controller.dailyEndField.isEnabled)
        enabled.controller.idleEnabledCheckbox.state = .off
        enabled.controller.dailyPauseEnabledCheckbox.state = .off
        enabled.controller.updateOptionalControlState()
        XCTAssertFalse(enabled.controller.idleThresholdField.isEnabled)
        XCTAssertFalse(enabled.controller.dailyStartField.isEnabled)
        XCTAssertFalse(enabled.controller.dailyEndField.isEnabled)
        enabled.controller.idleEnabledCheckbox.state = .on
        enabled.controller.dailyPauseEnabledCheckbox.state = .on
        enabled.controller.updateOptionalControlState()
        XCTAssertTrue(enabled.controller.idleThresholdField.isEnabled)
        XCTAssertTrue(enabled.controller.dailyStartField.isEnabled)
        XCTAssertTrue(enabled.controller.dailyEndField.isEnabled)
        for button in [enabled.controller.idleEnabledCheckbox, enabled.controller.dailyPauseEnabledCheckbox] {
            XCTAssertTrue(button.target === enabled.controller)
            XCTAssertNotNil(button.action)
            XCTAssertEqual(button.action, #selector(MenuPopoverViewController.updateOptionalControlState))
        }

        let disabled = SettingsHarness()
        disabled.controller.loadCurrentSettings()
        XCTAssertFalse(disabled.controller.idleThresholdField.isEnabled)
        XCTAssertFalse(disabled.controller.dailyStartField.isEnabled)
        XCTAssertFalse(disabled.controller.dailyEndField.isEnabled)
    }

    func testControlsExposeLabelsTitlesHelpFocusAndStandardSizes() throws {
        let harness = SettingsHarness(
            settings: try appTestSettings(
                idleThreshold: 30,
                dailyPause: try appTestPause()
            )
        )
        let controller = harness.controller

        for label in [
            controller.vpnHostLabel, controller.idleThresholdLabel,
            controller.dailyStartLabel, controller.dailyEndLabel
        ] {
            XCTAssertFalse(label.stringValue.isEmpty)
            XCTAssertFalse(label.isHidden)
        }
        for field in [
            controller.vpnHostField, controller.idleThresholdField,
            controller.dailyStartField, controller.dailyEndField
        ] {
            XCTAssertFalse(field.accessibilityTitle()?.isEmpty ?? true)
            XCTAssertFalse(field.accessibilityHelp()?.isEmpty ?? true)
            XCTAssertFalse(field.refusesFirstResponder)
            XCTAssertTrue(field.constraints.contains { $0.firstAttribute == .width && $0.constant >= 220 })
        }
        for button in [
            controller.idleEnabledCheckbox, controller.dailyPauseEnabledCheckbox,
            controller.weekendPauseCheckbox, controller.saveButton, controller.cancelButton,
            controller.resetButton, controller.checkEventAccessButton, controller.openPrivacySettingsButton
        ] {
            XCTAssertFalse(button.title.isEmpty)
            XCTAssertFalse(button.accessibilityTitle()?.isEmpty ?? true)
            XCTAssertFalse(button.accessibilityHelp()?.isEmpty ?? true)
            XCTAssertFalse(button.refusesFirstResponder)
            XCTAssertGreaterThan(button.fittingSize.width, 0)
            XCTAssertGreaterThan(button.fittingSize.height, 0)
        }
        for label in [controller.saveStatusLabel, controller.eventAccessLabel] {
            XCTAssertFalse(label.accessibilityHelp()?.isEmpty ?? true)
        }
        XCTAssertEqual(controller.idleEnabledCheckbox.cell?.controlSize, .regular)
        XCTAssertEqual(controller.dailyPauseEnabledCheckbox.cell?.controlSize, .regular)
    }

    func testMenuActionsTargetsKeyboardAndEnableStates() throws {
        let harness = ControllerHarness(settings: try appTestSettings())
        let view = harness.menuBarView
        let controller = harness.controller
        controller.render()

        XCTAssertTrue(view.enableMenuItem?.target === controller)
        XCTAssertEqual(view.enableMenuItem?.action, #selector(MouserAppController.enable))
        XCTAssertTrue(view.disableMenuItem?.target === controller)
        XCTAssertEqual(view.disableMenuItem?.action, #selector(MouserAppController.disable))
        XCTAssertTrue(view.settingsMenuItem.target === controller)
        XCTAssertEqual(view.settingsMenuItem.action, #selector(MouserAppController.showSettings))
        XCTAssertTrue(view.permissionAccessMenuItem.target === controller)
        XCTAssertEqual(view.permissionAccessMenuItem.action, #selector(MouserAppController.requestPermissionAccess))
        XCTAssertTrue(view.quitMenuItem.target === controller)
        XCTAssertEqual(view.quitMenuItem.action, #selector(MouserAppController.quit))
        XCTAssertEqual(view.quitMenuItem.keyEquivalent, "q")
        XCTAssertEqual(view.quitMenuItem.keyEquivalentModifierMask, .command)
        XCTAssertEqual(view.enableMenuItem?.isEnabled, false)
        XCTAssertEqual(view.disableMenuItem?.isEnabled, true)
        for item in [
            view.enableMenuItem, view.disableMenuItem, view.settingsMenuItem,
            view.permissionAccessMenuItem, view.quitMenuItem
        ] {
            XCTAssertFalse(item?.title.isEmpty ?? true)
            XCTAssertEqual(item?.isHidden, false)
        }
    }

    func testSettingsActionTargetsKeyboardAndPermissionBoundaries() {
        let harness = SettingsHarness()
        let controller = harness.controller

        for (button, action) in [
            (controller.saveButton, #selector(MenuPopoverViewController.save)),
            (controller.cancelButton, #selector(MenuPopoverViewController.cancel)),
            (controller.resetButton, #selector(MenuPopoverViewController.resetToCurrent)),
            (controller.checkEventAccessButton, #selector(MenuPopoverViewController.checkEventAccess)),
            (controller.openPrivacySettingsButton, #selector(MenuPopoverViewController.openPrivacySettings))
        ] {
            XCTAssertTrue(button.target === controller)
            XCTAssertEqual(button.action, action)
            XCTAssertTrue(button.isEnabled)
        }
        XCTAssertEqual(controller.saveButton.keyEquivalent, "\r")
        XCTAssertEqual(controller.cancelButton.keyEquivalent, "\u{1b}")

        controller.checkEventAccess()
        XCTAssertEqual(controller.eventAccessLabel.stringValue, "Event access preflight: granted")
        harness.urlOpener.result = false
        controller.openPrivacySettings()
        XCTAssertEqual(
            harness.urlOpener.openedURLs.map(\.absoluteString),
            ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]
        )
        XCTAssertTrue(
            controller.privacySettingsFailureLabel.stringValue.contains("System & App Protection Override")
        )
        XCTAssertEqual(harness.log.values, ["preflight", "render", "open", "render"])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.engine.enabledValues, [])
    }

    func testProductionControlsUseNoCustomGestureOrTargetInvocationShortcut() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("Sources/MouserAppSupport"),
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }

        for file in files {
            let body = try String(contentsOf: file, encoding: .utf8)
            for token in ["NS" + "GestureRecognizer", "send" + "Action", "perform" + "Selector"] {
                XCTAssertFalse(body.contains(token), file.lastPathComponent)
            }
        }
    }
}
