import AppKit
import XCTest
@testable import MouserCore
@testable import MouserPlatform
@testable import MouserAppSupport

@MainActor
final class MenuBarViewTests: XCTestCase {
    private func render(
        _ state: EngineState,
        eventAccess: Bool? = nil,
        into view: MenuBarView
    ) -> AppPresentation {
        let presentation = AppPresentation.make(
            state: state,
            eventAccess: eventAccess,
            cleanupIssues: [:]
        )
        view.render(
            presentation,
            isEnabled: state.settings.isEnabled,
            isShutdown: state.isShutdown,
            privacySettingsFailureText: nil
        )
        return presentation
    }

    private func withDrawingAppearance<T>(
        _ appearance: NSAppearance,
        body: () -> T
    ) -> T {
        var result: T!
        appearance.performAsCurrentDrawingAppearance {
            result = body()
        }
        return result
    }

    private func bitmap(from image: NSImage, scale: Int = 8) throws -> NSBitmapImageRep {
        let side = 18 * scale
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: side,
                pixelsHigh: side,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        guard image.size.width > 0, image.size.height > 0 else {
            return bitmap
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(
            in: NSRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        NSGraphicsContext.current = nil
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private func color(
        in bitmap: NSBitmapImageRep,
        at point: NSPoint,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> NSColor {
        let scale = CGFloat(bitmap.pixelsWide) / 18
        let x = min(max(Int((point.x * scale).rounded()), 0), bitmap.pixelsWide - 1)
        let y = min(max(Int(((18 - point.y) * scale).rounded()), 0), bitmap.pixelsHigh - 1)
        return try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), file: file, line: line)
    }

    private func assertPixel(
        in bitmap: NSBitmapImageRep,
        at point: NSPoint,
        is expected: NSColor,
        _ sample: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let actual = try color(in: bitmap, at: point, file: file, line: line)
        let expected = try XCTUnwrap(expected.usingColorSpace(.deviceRGB), file: file, line: line)
        XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.06, sample, file: file, line: line)
        XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.06, sample, file: file, line: line)
        XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.06, sample, file: file, line: line)
        XCTAssertEqual(actual.alphaComponent, 1, accuracy: 0.06, sample, file: file, line: line)
    }

    private func assertTransparent(
        in bitmap: NSBitmapImageRep,
        at point: NSPoint,
        _ sample: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let actual = try color(in: bitmap, at: point, file: file, line: line)
        XCTAssertEqual(actual.alphaComponent, 0, accuracy: 0.02, sample, file: file, line: line)
    }

    private func assertMouseImage(
        _ image: NSImage,
        statusColor: NSColor,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18), file: file, line: line)
        let bitmap = try bitmap(from: image)
        let scale = CGFloat(bitmap.pixelsWide) / 18
        let indicatorCenter = NSPoint(x: 10.1 * scale, y: (18 - 9.7) * scale)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let distance = hypot(CGFloat(x) - indicatorCenter.x, CGFloat(y) - indicatorCenter.y)
                if distance > 3.2 * scale, let actual = bitmap.colorAt(x: x, y: y),
                   actual.alphaComponent > 0.1 {
                    XCTAssertEqual(actual.redComponent, 1, accuracy: 0.06, "White artwork")
                    XCTAssertEqual(actual.greenComponent, 1, accuracy: 0.06, "White artwork")
                    XCTAssertEqual(actual.blueComponent, 1, accuracy: 0.06, "White artwork")
                }
            }
        }
        try assertPixel(in: bitmap, at: NSPoint(x: 10.1, y: 9.7), is: statusColor, "Palm indicator")
        var visiblePixels = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let actual = bitmap.colorAt(x: x, y: y), actual.alphaComponent > 0.1 {
                    visiblePixels += 1
                }
            }
        }
        XCTAssertGreaterThan(visiblePixels, 100, file: file, line: line)
    }

    func testStatusImageUsesUserArtworkAndOneStatusColor() throws {
        let view = MenuBarView()
        _ = render(EngineState(settings: try appTestSettings()), into: view)

        try assertMouseImage(view.statusItemImage, statusColor: .systemGreen)
        let bitmap = try bitmap(from: view.statusItemImage, scale: 1)
        for point in [
            NSPoint(x: 0.1, y: 0.1), NSPoint(x: 17.9, y: 0.1),
            NSPoint(x: 0.1, y: 17.9), NSPoint(x: 17.9, y: 17.9)
        ] {
            try assertTransparent(in: bitmap, at: point, "Artwork must leave its corners transparent")
        }
    }

    func testStatusImageKeepsPalmInteriorTransparentAt18Pixels() throws {
        let view = MenuBarView()
        _ = render(EngineState(settings: try appTestSettings()), into: view)

        let bitmap = try bitmap(from: view.statusItemImage, scale: 1)
        try assertTransparent(in: bitmap, at: NSPoint(x: 10.0, y: 6.0), "Palm interior")
    }

    func testMenuContainsRequiredActionsCommandQAndNoProductionStatusItem() {
        let view = MenuBarView()

        let titles = view.menu.items.map(\.title)
        for required in [
            "Enable Mouser", "Disable Mouser", "Settings...", "Permission Access...", "Quit Mouser"
        ] {
            XCTAssertTrue(titles.contains(required))
        }
        let quit = view.menu.items.first { $0.title == "Quit Mouser" }
        XCTAssertEqual(quit?.keyEquivalent, "q")
        XCTAssertEqual(quit?.keyEquivalentModifierMask, .command)
        XCTAssertTrue(titles.contains { $0.contains("Sleep service") })
        XCTAssertTrue(titles.contains { $0.contains("VPN") })
        XCTAssertFalse(titles.contains("Mouser is running"))
    }

    func testDisabledStatusImageUsesGreyMouseOutlineAndSavedIntentLabel() throws {
        let view = MenuBarView()
        let presentation = render(EngineState(), into: view)

        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.runtimeText))
        XCTAssertFalse(view.statusItemAccessibilityLabel.contains("Mouser: enabled"))
        try assertMouseImage(view.statusItemImage, statusColor: .systemGray)
    }

    func testEnabledWithoutCallUsesGreenArtworkAndNoCallLabel() throws {
        let view = MenuBarView()
        let presentation = render(EngineState(settings: try appTestSettings()), into: view)

        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.runtimeText))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains("No activity call yet"))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.activityHelpText))
        try assertMouseImage(view.statusItemImage, statusColor: .systemGreen)
    }

    func testPermittedPostedCallUsesGreenMouseAndDeliveryUnconfirmedLabel() throws {
        var state = EngineState(settings: try appTestSettings())
        state.lastNativeActionResult = .posted(at: appTestDate())
        let view = MenuBarView()
        let presentation = render(state, into: view)

        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.runtimeText))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.lastActivityText))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.activityHelpText))
        XCTAssertFalse(view.statusItemAccessibilityLabel.contains("event delivered"))
        XCTAssertFalse(view.statusItemAccessibilityLabel.contains("Slack active"))
        try assertMouseImage(view.statusItemImage, statusColor: .systemGreen)
    }

    func testPauseAndBlockedStatesUseAmberArtworkAndMeaningLabels() throws {
        let cases: [(ActivityPauseReason, String)] = [
            (.dailySlackInterval, "Slack activity paused: daily interval"),
            (.slackWeekend, "Slack activity paused: weekend"),
            (.screenLocked, "Native activity: screen is locked"),
            (.idleThresholdNotMet, "Native activity: idle threshold not met")
        ]

        for (reason, expectedText) in cases {
            var state = EngineState(settings: try appTestSettings())
            state.activityPauseReasons = [reason]
            state.lastNativeActionResult = .posted(at: appTestDate())
            let view = MenuBarView()
            let presentation = render(state, into: view)

            XCTAssertEqual(presentation.activityText, expectedText)
            XCTAssertTrue(view.statusItemAccessibilityLabel.contains("Mouser: enabled"), expectedText)
            XCTAssertTrue(view.statusItemAccessibilityLabel.contains(expectedText))
            try assertMouseImage(view.statusItemImage, statusColor: .systemOrange)
        }
    }

    func testNativeErrorUsesRedMouseIconAndActualErrorLabel() throws {
        var state = EngineState(settings: try appTestSettings())
        state.nativeActionError = .nativeFailure("post failed")
        state.lastNativeActionResult = .posted(at: appTestDate())
        let view = MenuBarView()
        let presentation = render(state, into: view)

        XCTAssertTrue(view.statusItemAccessibilityLabel.contains("Mouser: enabled"))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains("post failed"))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.activityHelpText))
        try assertMouseImage(view.statusItemImage, statusColor: .systemRed)
    }

    func testPersistenceSleepAndVPNErrorsUseRedArtworkAndErrorText() throws {
        var persistenceState = EngineState(settings: try appTestSettings())
        persistenceState.persistenceError = .saveFailed("disk full")
        var sleepState = EngineState(settings: try appTestSettings())
        sleepState.sleepPreventionError = .startFailed("sleep start")
        var vpnState = EngineState(settings: try appTestSettings(host: "vpn.internal.example"))
        vpnState.vpnError = .exited(status: 2, reason: "ping failed")

        for (state, expectedText) in [
            (persistenceState, "disk full"),
            (sleepState, "sleep start"),
            (vpnState, "ping failed")
        ] {
            let view = MenuBarView()
            _ = render(state, into: view)

            XCTAssertTrue(view.statusItemAccessibilityLabel.contains("Mouser: enabled"))
            XCTAssertTrue(view.statusItemAccessibilityLabel.contains(expectedText))
            try assertMouseImage(view.statusItemImage, statusColor: .systemRed)
        }
    }

    func testSuppressedCallUsesGreenArtworkAndRetainsDeliveryDisclaimer() throws {
        var state = EngineState(settings: try appTestSettings())
        state.lastNativeActionResult = .suppressed(reason: "manual suppression")
        let view = MenuBarView()
        let presentation = render(state, into: view)

        XCTAssertTrue(view.statusItemAccessibilityLabel.contains("Mouser: enabled"))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains("Last activity result: manual suppression"))
        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(presentation.activityHelpText))
        try assertMouseImage(view.statusItemImage, statusColor: .systemGreen)
    }

    func testDisabledAndShutdownUseGreyMouseDespiteOlderPostedCall() throws {
        let view = MenuBarView()
        var state = EngineState(settings: try appTestSettings(isEnabled: false))
        state.lastNativeActionResult = .posted(at: appTestDate())
        let disabled = render(state, into: view)

        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(disabled.runtimeText))
        try assertMouseImage(view.statusItemImage, statusColor: .systemGray)

        state.settings = try appTestSettings()
        state.isShutdown = true
        state.nativeActionError = .nativeFailure("late failure")
        let shutdown = render(state, into: view)

        XCTAssertTrue(view.statusItemAccessibilityLabel.contains(shutdown.runtimeText))
        XCTAssertFalse(view.statusItemAccessibilityLabel.contains("Mouser: enabled"))
        try assertMouseImage(view.statusItemImage, statusColor: .systemGray)
    }

    func testRuntimeMenuItemReceivesTheMouseStatusImage() throws {
        let view = MenuBarView()
        let runtimeItem = try XCTUnwrap(view.menu.items.first { $0.title == "Mouser: disabled" })
        _ = render(EngineState(settings: try appTestSettings()), into: view)

        let image = try XCTUnwrap(runtimeItem.image)

        XCTAssertTrue(image === view.statusItemImage)
        try assertMouseImage(image, statusColor: .systemGreen)
    }

    private func setValidPopoverDraft(
        _ harness: PopoverHarness,
        host: String = "vpn.internal.example",
        idle: String? = "30",
        start: String = "22:00",
        end: String = "02:00",
        weekends: Bool = true
    ) {
        let controls = harness.controller
        controls.vpnHostField.stringValue = host
        controls.idleEnabledCheckbox.state = idle == nil ? .off : .on
        controls.idleThresholdField.stringValue = idle ?? "hidden idle"
        controls.dailyPauseEnabledCheckbox.state = .on
        controls.dailyStartField.stringValue = start
        controls.dailyEndField.stringValue = end
        controls.weekendPauseCheckbox.state = weekends ? .on : .off
    }

    private func assertNoPopoverEngineWrite(_ harness: PopoverHarness) {
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.engine.enabledValues, [])
    }

    private func failPrivacySettingsOpen(_ harness: PopoverHarness) {
        harness.urlOpener.result = false
        harness.controller.showSettings()
        harness.controller.openPrivacySettings()

        let instructions = AppSupportConfiguration.privacySettingsManualInstructions
        XCTAssertEqual(harness.controller.privacySettingsFailureLabel.stringValue, instructions)
        XCTAssertEqual(harness.controller.statusPrivacySettingsFailureLabel.stringValue, instructions)
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)
    }

    private func assertPrivacyFailureInstructionsRetained(
        _ controls: MenuPopoverViewController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let instructions = AppSupportConfiguration.privacySettingsManualInstructions
        XCTAssertEqual(controls.privacySettingsFailureLabel.stringValue, instructions, file: file, line: line)
        XCTAssertEqual(controls.statusPrivacySettingsFailureLabel.stringValue, instructions, file: file, line: line)

        controls.showSettings()
        XCTAssertFalse(controls.privacySettingsFailureLabel.isHiddenOrHasHiddenAncestor, file: file, line: line)
        controls.showStatus()
        XCTAssertFalse(controls.statusPrivacySettingsFailureLabel.isHiddenOrHasHiddenAncestor, file: file, line: line)
    }

    private func measuredPopoverSize(_ controls: MenuPopoverViewController) -> NSSize {
        let sectionView = controls.selectedSection == .status ? controls.statusView : controls.settingsView
        sectionView.layoutSubtreeIfNeeded()
        let height = controls.sectionControl.fittingSize.height + sectionView.fittingSize.height + 44
        return NSSize(width: 420, height: height)
    }

    private func assertLatePopoverSize(
        _ controls: MenuPopoverViewController,
        equals expected: NSSize,
        callbackSizes: [NSSize],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(controls.preferredContentSize, expected, file: file, line: line)
        XCTAssertEqual(controls.view.frame.size, expected, file: file, line: line)
        XCTAssertEqual(callbackSizes.last, expected, file: file, line: line)
    }

    func testPopoverProvidesNativeStatusAndSettingsNavigation() {
        let harness = PopoverHarness()
        let controls = harness.controller

        XCTAssertEqual(controls.selectedSection, .status)
        XCTAssertEqual(controls.sectionControl.segmentCount, 2)
        XCTAssertEqual(controls.sectionControl.label(forSegment: 0), "Status")
        XCTAssertEqual(controls.sectionControl.label(forSegment: 1), "Settings")
        XCTAssertEqual(controls.sectionControl.selectedSegment, 0)
        XCTAssertFalse(controls.statusView.isHidden)
        XCTAssertTrue(controls.settingsView.isHidden)
        XCTAssertFalse(controls.sectionControl.translatesAutoresizingMaskIntoConstraints)
        XCTAssertTrue(controls.statusView.isDescendant(of: controls.view))
        XCTAssertTrue(controls.settingsView.isDescendant(of: controls.view))
        XCTAssertTrue(controls.cardView.isDescendant(of: controls.view))
        XCTAssertEqual(controls.quitButton.title, "Quit Mouser")
        XCTAssertEqual(controls.quitButton.keyEquivalent, "q")
        XCTAssertEqual(controls.quitButton.keyEquivalentModifierMask, .command)
        XCTAssertTrue(controls.quitButton.target === controls)
        XCTAssertEqual(controls.quitButton.action, #selector(MenuPopoverViewController.quit))

        for stack in [
            controls.activitySection, controls.scheduleSection,
            controls.servicesSection, controls.permissionSection
        ] {
            XCTAssertEqual(stack.orientation, .vertical)
            XCTAssertFalse(stack.translatesAutoresizingMaskIntoConstraints)
        }

        controls.showSettings()
        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertEqual(controls.sectionControl.selectedSegment, 1)
        XCTAssertTrue(controls.statusView.isHidden)
        XCTAssertFalse(controls.settingsView.isHidden)

        controls.showStatus()
        XCTAssertEqual(controls.selectedSection, .status)
        XCTAssertEqual(controls.sectionControl.selectedSegment, 0)
        XCTAssertFalse(controls.statusView.isHidden)
        XCTAssertTrue(controls.settingsView.isHidden)
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.engine.enabledValues, [])
    }

    func testPopoverStatusFooterUsesBundleVersionAndAccessibleAuthorAction() throws {
        let harness = PopoverHarness()
        let controls = harness.controller
        let metadataVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

        XCTAssertEqual(
            controls.versionLabel.stringValue,
            AppSupportConfiguration.statusVersionText(metadataVersion)
        )
        XCTAssertEqual(AppSupportConfiguration.statusVersionText(nil), "Version development")
        XCTAssertEqual(AppSupportConfiguration.statusVersionText(""), "Version development")
        XCTAssertEqual(controls.authorLinkButton.title, "Made by Andrei Glotov")
        XCTAssertEqual(controls.versionLabel.font?.pointSize, NSFont.smallSystemFontSize)
        XCTAssertEqual(controls.authorLinkButton.font?.pointSize, NSFont.smallSystemFontSize)
        XCTAssertEqual(controls.authorLinkButton.accessibilityTitle(), "Made by Andrei Glotov")
        XCTAssertFalse(controls.authorLinkButton.accessibilityHelp()?.isEmpty ?? true)
        XCTAssertEqual(controls.authorLinkButton.toolTip, "https://github.com/andreiGl")
        XCTAssertTrue(controls.statusFooterView.isDescendant(of: controls.statusView))
        XCTAssertFalse(controls.statusFooterView.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(controls.authorLinkButton.isEnabled)
        XCTAssertFalse(controls.authorLinkButton.refusesFirstResponder)
        XCTAssertTrue(controls.authorLinkButton.target === harness.controllerHarness.controller)
        XCTAssertEqual(controls.authorLinkButton.action, #selector(MouserAppController.openAuthorProfile))

        controls.authorLinkButton.performClick(nil)

        XCTAssertEqual(harness.urlOpener.openedURLs.map(\.absoluteString), ["https://github.com/andreiGl"])
        XCTAssertEqual(harness.log.values, ["open"])
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverStatusFooterPlacesCanadianFlagAfterAuthor() throws {
        let controls = PopoverHarness().controller
        let footerViews = controls.statusFooterView.arrangedSubviews
        let flagLabel = try XCTUnwrap(
            footerViews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "🇨🇦" },
            "Mouser needs a Canadian flag in the author footer"
        )
        let flagIndex = try XCTUnwrap(footerViews.firstIndex(of: flagLabel))
        let authorIndex = try XCTUnwrap(footerViews.firstIndex(of: controls.authorLinkButton))

        XCTAssertEqual(flagIndex, authorIndex + 1)
        XCTAssertEqual(flagLabel.font?.pointSize, NSFont.smallSystemFontSize)
        XCTAssertEqual(flagLabel.accessibilityTitle(), "Canada")
        XCTAssertFalse(flagLabel.isHiddenOrHasHiddenAncestor)
    }

    func testPopoverFooterContributesToSizeAndSurvivesRendersWithoutDraftChanges() throws {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        setValidPopoverDraft(harness)
        controls.vpnHostErrorLabel.stringValue = "draft host error"
        let draftHost = controls.vpnHostField.stringValue
        let draftIdle = controls.idleThresholdField.stringValue
        let draftDaily = controls.dailyStartField.stringValue
        let versionText = controls.versionLabel.stringValue
        controls.showStatus()

        for state in [EngineState(), EngineState(settings: try appTestSettings())] {
            let presentation = AppPresentation.make(state: state, eventAccess: nil, cleanupIssues: [:])
            controls.render(presentation, statusItemImage: NSImage(), isEnabled: state.settings.isEnabled)

            XCTAssertEqual(controls.preferredContentSize, measuredPopoverSize(controls))
            XCTAssertGreaterThan(controls.statusFooterView.fittingSize.width, 0)
            XCTAssertGreaterThan(controls.statusFooterView.fittingSize.height, 0)
            XCTAssertFalse(controls.statusFooterView.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(controls.versionLabel.stringValue, versionText)
        }
        XCTAssertEqual(controls.vpnHostField.stringValue, draftHost)
        XCTAssertEqual(controls.idleThresholdField.stringValue, draftIdle)
        XCTAssertEqual(controls.dailyStartField.stringValue, draftDaily)
        XCTAssertEqual(controls.vpnHostErrorLabel.stringValue, "draft host error")
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverStatusShowsSavedIntentIconAndFactualSections() throws {
        var state = EngineState(
            settings: try appTestSettings(
                dailyPause: try appTestPause(),
                weekends: true,
                host: "vpn.internal.example"
            )
        )
        state.activityPauseReasons = [.dailySlackInterval]
        state.sleepPreventionActive = true
        state.vpnActive = true
        state.lastNativeActionResult = .posted(at: appTestDate())
        state.lastVPNCompletion = ServiceCompletion(
            token: appTestToken(),
            exitStatus: 2,
            failureReason: "ping failed"
        )
        state.persistenceError = .saveFailed("disk full")
        let issue = ProcessCleanupIssue(
            token: appTestToken(resource: .sleepPrevention),
            resource: .sleepPrevention,
            outcome: .collected,
            exitStatus: 9,
            reason: "sleep cleanup failed"
        )
        let presentation = AppPresentation.make(
            state: state,
            eventAccess: nil,
            cleanupIssues: [.sleepPrevention: issue]
        )
        let image = NSImage()
        let harness = PopoverHarness(settings: state.settings)
        let controls = harness.controller
        controls.vpnHostField.stringValue = "draft.internal"
        controls.vpnHostErrorLabel.stringValue = "draft error"

        controls.render(presentation, statusItemImage: image, isEnabled: true)

        XCTAssertEqual(controls.titleLabel.stringValue, "Mouser")
        XCTAssertEqual(controls.runtimeTextLabel.stringValue, presentation.runtimeText)
        XCTAssertEqual(controls.enableSwitch.state, .on)
        XCTAssertTrue(controls.statusImageView.image === image)
        XCTAssertTrue(controls.statusImageView.accessibilityLabel()?.contains("enabled") ?? false)
        XCTAssertFalse(controls.statusImageView.accessibilityHelp()?.isEmpty ?? true)
        XCTAssertEqual(controls.activitySectionLabel.stringValue, "Activity")
        XCTAssertEqual(controls.scheduleSectionLabel.stringValue, "Schedule")
        XCTAssertEqual(controls.servicesSectionLabel.stringValue, "Services")
        XCTAssertEqual(controls.permissionSectionLabel.stringValue, "Permission")
        XCTAssertEqual(controls.activityTextLabel.stringValue, presentation.activityText)
        XCTAssertEqual(controls.scheduleTextLabel.stringValue, presentation.scheduleText)
        XCTAssertTrue(controls.scheduleTextLabel.stringValue.contains("22:00"))
        XCTAssertTrue(controls.scheduleTextLabel.stringValue.contains("02:00"))
        XCTAssertEqual(controls.sleepTextLabel.stringValue, presentation.sleepText)
        XCTAssertEqual(controls.vpnTextLabel.stringValue, presentation.vpnText)
        XCTAssertEqual(controls.vpnCompletionTextLabel.stringValue, presentation.vpnCompletionText)
        XCTAssertEqual(controls.eventAccessTextLabel.stringValue, presentation.eventAccessText)
        XCTAssertEqual(controls.lastActivityTextLabel.stringValue, presentation.lastActivityText)
        XCTAssertEqual(controls.activityHelpTextLabel.stringValue, presentation.activityHelpText)
        XCTAssertEqual(controls.persistenceTextLabel.stringValue, presentation.persistenceText)
        XCTAssertTrue(controls.cleanupTextLabel.stringValue.contains("sleep cleanup failed"))
        XCTAssertEqual(controls.vpnHostField.stringValue, "draft.internal")
        XCTAssertEqual(controls.vpnHostErrorLabel.stringValue, "draft error")
        for text in [controls.vpnTextLabel.stringValue, controls.vpnCompletionTextLabel.stringValue] {
            XCTAssertFalse(text.contains("connected"))
            XCTAssertFalse(text.contains("authenticated"))
            XCTAssertFalse(text.contains("Slack active"))
        }
        assertNoPopoverEngineWrite(harness)
    }

    func testReviewUI004CleanupIssuesWithSharedReasonIncludeResourceNames() throws {
        let reason = "collection failed"
        let sleep = ProcessCleanupIssue(
            token: appTestToken(resource: .sleepPrevention, operationID: 10),
            resource: .sleepPrevention,
            outcome: .collected,
            exitStatus: 9,
            reason: reason
        )
        let vpn = ProcessCleanupIssue(
            token: appTestToken(resource: .vpn, operationID: 11),
            resource: .vpn,
            outcome: .unresolved,
            exitStatus: nil,
            reason: reason
        )
        let harness = PopoverHarness(settings: try appTestSettings(host: "vpn.internal.example"))
        let controls = harness.controller
        let presentation = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: nil,
            cleanupIssues: [.sleepPrevention: sleep, .vpn: vpn]
        )

        controls.render(presentation, statusItemImage: NSImage(), isEnabled: true)

        XCTAssertEqual(
            controls.cleanupTextLabel.stringValue,
            "Cleanup sleep prevention: collection failed\nCleanup VPN: collection failed"
        )
        XCTAssertFalse(controls.cleanupTextLabel.isHiddenOrHasHiddenAncestor)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverSettingsExposeLabelsAccessibilityActionsAndEmptyDefaults() {
        let harness = PopoverHarness()
        let controls = harness.controller

        controls.prepareForPopover()

        for field in [
            controls.vpnHostField, controls.idleThresholdField,
            controls.dailyStartField, controls.dailyEndField
        ] {
            XCTAssertEqual(field.stringValue, "")
            XCTAssertFalse(field.accessibilityTitle()?.isEmpty ?? true)
            XCTAssertFalse(field.accessibilityHelp()?.isEmpty ?? true)
        }
        XCTAssertEqual(controls.idleThresholdField.isEnabled, false)
        XCTAssertEqual(controls.dailyStartField.isEnabled, false)
        XCTAssertEqual(controls.dailyEndField.isEnabled, false)
        XCTAssertEqual(controls.idleEnabledCheckbox.state, .off)
        XCTAssertEqual(controls.dailyPauseEnabledCheckbox.state, .off)
        XCTAssertEqual(controls.weekendPauseCheckbox.state, .off)
        XCTAssertEqual(controls.vpnHostLabel.stringValue, "VPN host")
        XCTAssertEqual(controls.idleThresholdLabel.stringValue, "Idle threshold in seconds")
        XCTAssertEqual(controls.dailyStartLabel.stringValue, "Daily pause start (HH:mm)")
        XCTAssertEqual(controls.dailyEndLabel.stringValue, "Daily pause end (HH:mm)")
        XCTAssertEqual(controls.idleEnabledCheckbox.title, "Use idle threshold")
        XCTAssertEqual(controls.dailyPauseEnabledCheckbox.title, "Use daily Slack pause")
        XCTAssertEqual(controls.weekendPauseCheckbox.title, "Pause Slack activity on weekends")

        for (button, title) in [
            (controls.saveButton, "Save"),
            (controls.cancelButton, "Cancel"),
            (controls.resetButton, "Reset to Current"),
            (controls.checkEventAccessButton, "Check Event Access"),
            (controls.openPrivacySettingsButton, "Open Privacy Settings")
        ] {
            XCTAssertEqual(button.title, title)
            XCTAssertFalse(button.accessibilityTitle()?.isEmpty ?? true)
            XCTAssertFalse(button.accessibilityHelp()?.isEmpty ?? true)
            XCTAssertTrue(button.target === controls)
        }
        XCTAssertEqual(controls.saveButton.action, #selector(MenuPopoverViewController.save))
        XCTAssertEqual(controls.cancelButton.action, #selector(MenuPopoverViewController.cancel))
        XCTAssertEqual(controls.resetButton.action, #selector(MenuPopoverViewController.resetToCurrent))
        XCTAssertEqual(controls.checkEventAccessButton.action, #selector(MenuPopoverViewController.checkEventAccess))
        XCTAssertEqual(controls.openPrivacySettingsButton.action, #selector(MenuPopoverViewController.openPrivacySettings))
        XCTAssertEqual(controls.saveButton.keyEquivalent, "\r")
        XCTAssertEqual(controls.cancelButton.keyEquivalent, "\u{1b}")
        for control in [controls.sectionControl, controls.enableSwitch, controls.quitButton] as [NSControl] {
            XCTAssertFalse(control.accessibilityTitle()?.isEmpty ?? true)
            XCTAssertFalse(control.accessibilityHelp()?.isEmpty ?? true)
        }
        for label in [
            controls.vpnHostErrorLabel, controls.idleErrorLabel, controls.dailyPauseErrorLabel,
            controls.persistenceErrorLabel, controls.privacySettingsFailureLabel
        ] {
            XCTAssertFalse(label.accessibilityHelp()?.isEmpty ?? true)
        }
        for label in [
            controls.vpnTextLabel, controls.vpnHostErrorLabel, controls.idleErrorLabel,
            controls.dailyPauseErrorLabel, controls.persistenceErrorLabel,
            controls.privacySettingsFailureLabel, controls.cleanupTextLabel
        ] {
            XCTAssertEqual(label.maximumNumberOfLines, 0)
            XCTAssertEqual(label.lineBreakMode, .byWordWrapping)
            XCTAssertGreaterThan(label.preferredMaxLayoutWidth, 0)
            XCTAssertLessThanOrEqual(label.preferredMaxLayoutWidth, 380)
        }
        XCTAssertTrue(
            controls.cardView.constraints.contains {
                $0.firstAttribute == .width && $0.relation == .equal && $0.constant == 420 && $0.isActive
            }
        )
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverOptionalControlStatesRespondWithoutEngineWrites() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.prepareForPopover()

        XCTAssertFalse(controls.idleThresholdField.isEnabled)
        XCTAssertFalse(controls.dailyStartField.isEnabled)
        XCTAssertFalse(controls.dailyEndField.isEnabled)

        controls.idleEnabledCheckbox.state = .on
        controls.dailyPauseEnabledCheckbox.state = .on
        controls.updateOptionalControlState()
        XCTAssertTrue(controls.idleThresholdField.isEnabled)
        XCTAssertTrue(controls.dailyStartField.isEnabled)
        XCTAssertTrue(controls.dailyEndField.isEnabled)

        controls.idleEnabledCheckbox.state = .off
        controls.dailyPauseEnabledCheckbox.state = .off
        controls.updateOptionalControlState()
        XCTAssertFalse(controls.idleThresholdField.isEnabled)
        XCTAssertFalse(controls.dailyStartField.isEnabled)
        XCTAssertFalse(controls.dailyEndField.isEnabled)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverInvalidHostKeepsDraftAndSettingsWithoutEngineChanges() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        controls.vpnHostField.stringValue = "two hosts"

        controls.save()

        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertEqual(controls.vpnHostField.stringValue, "two hosts")
        XCTAssertFalse(controls.vpnHostErrorLabel.stringValue.isEmpty)
        XCTAssertEqual(harness.alert.accessibilityMessages.count, 1)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverRejectsInvalidIdleAndScheduleWithoutApplyOrDismissal() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        controls.idleEnabledCheckbox.state = .on
        controls.idleThresholdField.stringValue = "bad"

        controls.save()

        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertFalse(controls.idleErrorLabel.stringValue.isEmpty)
        assertNoPopoverEngineWrite(harness)

        controls.idleEnabledCheckbox.state = .off
        controls.dailyPauseEnabledCheckbox.state = .on
        controls.dailyStartField.stringValue = "09:00"
        controls.dailyEndField.stringValue = "09:00"
        controls.save()

        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertFalse(controls.dailyPauseErrorLabel.stringValue.isEmpty)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverValidSaveAppliesOnceAndReturnsStatusWithoutChangingEnabledIntent() throws {
        let harness = PopoverHarness(settings: try appTestSettings())
        let controls = harness.controller
        controls.showSettings()
        setValidPopoverDraft(harness)

        controls.save()

        let expected = try appTestSettings(
            idleThreshold: 30,
            dailyPause: try appTestPause(),
            weekends: true,
            host: "vpn.internal.example"
        )
        XCTAssertEqual(harness.engine.appliedSettings, [expected])
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.log.values, ["apply", "render"])
        XCTAssertEqual(controls.selectedSection, .status)
        XCTAssertEqual(controls.saveStatusLabel.stringValue, "Settings saved")
    }

    func testPopoverCancelDiscardsDraftWithoutApplyAndReturnsStatus() throws {
        let settings = try appTestSettings(
            idleThreshold: 45,
            dailyPause: try appTestPause("09:00", "17:00"),
            weekends: true,
            host: "current.internal"
        )
        let harness = PopoverHarness(settings: settings)
        let controls = harness.controller
        controls.showSettings()
        setValidPopoverDraft(harness, weekends: false)
        controls.vpnHostErrorLabel.stringValue = "draft host error"
        controls.idleErrorLabel.stringValue = "draft idle error"
        controls.dailyPauseErrorLabel.stringValue = "draft daily error"

        controls.cancel()

        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(harness.engine.enabledValues, [])
        XCTAssertEqual(harness.log.values, [])
        XCTAssertEqual(controls.selectedSection, .status)
        XCTAssertEqual(controls.sectionControl.selectedSegment, 0)
        XCTAssertFalse(controls.statusView.isHidden)
        XCTAssertTrue(controls.settingsView.isHidden)
        XCTAssertEqual(controls.vpnHostField.stringValue, "current.internal")
        XCTAssertEqual(controls.idleEnabledCheckbox.state, .on)
        XCTAssertEqual(controls.idleThresholdField.stringValue, "45")
        XCTAssertEqual(controls.dailyPauseEnabledCheckbox.state, .on)
        XCTAssertEqual(controls.dailyStartField.stringValue, "09:00")
        XCTAssertEqual(controls.dailyEndField.stringValue, "17:00")
        XCTAssertEqual(controls.weekendPauseCheckbox.state, .on)
        XCTAssertEqual(controls.vpnHostErrorLabel.stringValue, "")
        XCTAssertEqual(controls.idleErrorLabel.stringValue, "")
        XCTAssertEqual(controls.dailyPauseErrorLabel.stringValue, "")

        controls.showSettings()

        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertEqual(controls.vpnHostField.stringValue, "current.internal")
        XCTAssertEqual(controls.idleEnabledCheckbox.state, .on)
        XCTAssertEqual(controls.idleThresholdField.stringValue, "45")
        XCTAssertEqual(controls.dailyPauseEnabledCheckbox.state, .on)
        XCTAssertEqual(controls.dailyStartField.stringValue, "09:00")
        XCTAssertEqual(controls.dailyEndField.stringValue, "17:00")
        XCTAssertEqual(controls.weekendPauseCheckbox.state, .on)
        XCTAssertEqual(controls.vpnHostErrorLabel.stringValue, "")
        XCTAssertEqual(controls.idleErrorLabel.stringValue, "")
        XCTAssertEqual(controls.dailyPauseErrorLabel.stringValue, "")
        XCTAssertEqual(harness.log.values, [])
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverResetReloadsCurrentWithoutApplyOrSwitchingSection() throws {
        let settings = try appTestSettings(
            idleThreshold: 45,
            dailyPause: try appTestPause("09:00", "17:00"),
            weekends: true,
            host: "current.internal"
        )
        let harness = PopoverHarness(settings: settings)
        let controls = harness.controller
        controls.showSettings()
        let initialSize = controls.preferredContentSize
        let longText = String(repeating: "Long form failure text ", count: 12)
        let lateLabels = [
            controls.vpnHostErrorLabel, controls.idleErrorLabel, controls.dailyPauseErrorLabel,
            controls.persistenceErrorLabel, controls.saveStatusLabel
        ]
        for label in lateLabels {
            label.stringValue = longText
        }
        controls.render(
            AppPresentation.make(state: harness.engine.state, eventAccess: nil, cleanupIssues: [:]),
            statusItemImage: NSImage(),
            isEnabled: harness.engine.state.settings.isEnabled
        )
        let expandedSize = controls.preferredContentSize
        XCTAssertGreaterThan(expandedSize.height, initialSize.height)
        setValidPopoverDraft(harness, weekends: false)
        var callbackSizes: [NSSize] = []
        var callbackLabels: [[String]] = []
        controls.onPreferredContentSizeChange = { size in
            callbackSizes.append(size)
            callbackLabels.append(lateLabels.map(\.stringValue))
        }

        controls.resetToCurrent()

        let expectedSize = measuredPopoverSize(controls)
        XCTAssertLessThan(expectedSize.height, expandedSize.height)
        assertLatePopoverSize(controls, equals: expectedSize, callbackSizes: callbackSizes)
        XCTAssertEqual(callbackLabels.last, Array(repeating: "", count: lateLabels.count))
        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertEqual(controls.vpnHostField.stringValue, "current.internal")
        XCTAssertEqual(controls.idleEnabledCheckbox.state, .on)
        XCTAssertEqual(controls.idleThresholdField.stringValue, "45")
        XCTAssertEqual(controls.dailyPauseEnabledCheckbox.state, .on)
        XCTAssertEqual(controls.dailyStartField.stringValue, "09:00")
        XCTAssertEqual(controls.dailyEndField.stringValue, "17:00")
        XCTAssertEqual(controls.weekendPauseCheckbox.state, .on)
        for label in lateLabels {
            XCTAssertEqual(label.stringValue, "")
        }
        XCTAssertEqual(harness.log.values, [])
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverReopeningReloadsCurrentInsteadOfAbandonedDraft() throws {
        let harness = PopoverHarness(settings: try appTestSettings(host: "current.internal"))
        let controls = harness.controller
        controls.showSettings()

        controls.prepareForPopover()
        XCTAssertEqual(controls.selectedSection, .status)
        XCTAssertEqual(controls.sectionControl.selectedSegment, 0)
        XCTAssertFalse(controls.statusView.isHidden)
        XCTAssertTrue(controls.settingsView.isHidden)
        XCTAssertEqual(controls.vpnHostField.stringValue, "current.internal")

        controls.vpnHostField.stringValue = "abandoned.internal"
        controls.idleThresholdField.stringValue = "90"
        controls.vpnHostErrorLabel.stringValue = "draft error"
        controls.prepareForPopover()

        XCTAssertEqual(controls.vpnHostField.stringValue, "current.internal")
        XCTAssertEqual(controls.idleThresholdField.stringValue, "")
        XCTAssertEqual(controls.vpnHostErrorLabel.stringValue, "")
        XCTAssertEqual(harness.engine.restoreCount, 0)
        XCTAssertEqual(harness.engine.reconcileCount, 0)
        XCTAssertEqual(harness.log.values, [])
        assertNoPopoverEngineWrite(harness)
    }

    func testReviewUI003CancelRetainsPrivacyFailureInstructions() {
        let harness = PopoverHarness()
        let controls = harness.controller
        failPrivacySettingsOpen(harness)

        controls.cancel()

        XCTAssertEqual(controls.selectedSection, .status)
        assertPrivacyFailureInstructionsRetained(controls)
        XCTAssertEqual(harness.log.values, ["open", "render"])
        assertNoPopoverEngineWrite(harness)
    }

    func testReviewUI003ResetRetainsPrivacyFailureInstructions() {
        let harness = PopoverHarness()
        let controls = harness.controller
        failPrivacySettingsOpen(harness)

        controls.resetToCurrent()

        XCTAssertEqual(controls.selectedSection, .settings)
        assertPrivacyFailureInstructionsRetained(controls)
        XCTAssertEqual(harness.log.values, ["open", "render"])
        assertNoPopoverEngineWrite(harness)
    }

    func testReviewUI003PrepareForPopoverRetainsPrivacyFailureInstructions() {
        let harness = PopoverHarness()
        let controls = harness.controller
        failPrivacySettingsOpen(harness)

        controls.prepareForPopover()

        XCTAssertEqual(controls.selectedSection, .status)
        assertPrivacyFailureInstructionsRetained(controls)
        XCTAssertEqual(harness.log.values, ["open", "render"])
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverHeaderSwitchingRetainsDraftAndValidationErrors() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        controls.vpnHostField.stringValue = "draft.internal"
        controls.vpnHostErrorLabel.stringValue = "draft error"

        controls.showStatus()

        XCTAssertEqual(controls.selectedSection, .status)
        XCTAssertEqual(controls.vpnHostField.stringValue, "draft.internal")
        XCTAssertEqual(controls.vpnHostErrorLabel.stringValue, "draft error")

        controls.showSettings()

        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertEqual(controls.vpnHostField.stringValue, "draft.internal")
        XCTAssertEqual(controls.vpnHostErrorLabel.stringValue, "draft error")
        XCTAssertEqual(harness.engine.restoreCount, 0)
        XCTAssertEqual(harness.engine.reconcileCount, 0)
        XCTAssertEqual(harness.log.values, [])
        assertNoPopoverEngineWrite(harness)
    }


    func testPopoverEnableUsesControllerGrantedPreflightAndPreventsRepeatWork() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.enableSwitch.state = .on

        controls.enabledSwitchDidChange()

        XCTAssertEqual(harness.log.values, ["preflight", "setEnabled(true)", "render"])
        XCTAssertEqual(harness.engine.enabledValues, [true])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        XCTAssertEqual(
            harness.controllerHarness.menuBarView.renderedPresentation?.eventAccessText,
            "Event access preflight: granted"
        )

        let firstLog = harness.log.values
        controls.enabledSwitchDidChange()
        XCTAssertEqual(harness.log.values, firstLog)
    }

    func testPopoverEnableUsesControllerRequestOutcomesAndPreventsRepeatWork() {
        for requestResult in [false, true] {
            let harness = PopoverHarness(preflightResults: [false], requestResult: requestResult)
            let controls = harness.controller
            controls.enableSwitch.state = .on

            controls.enabledSwitchDidChange()

            XCTAssertEqual(harness.log.values, ["preflight", "request", "setEnabled(true)", "render"])
            XCTAssertEqual(harness.engine.enabledValues, [true])
            XCTAssertEqual(harness.engine.appliedSettings, [])
            let expected = requestResult
                ? "Event access request result: granted"
                : "Event access request result: denied"
            XCTAssertEqual(
                harness.controllerHarness.menuBarView.renderedPresentation?.eventAccessText,
                expected
            )

            let firstLog = harness.log.values
            controls.enabledSwitchDidChange()
            XCTAssertEqual(harness.log.values, firstLog)
        }
    }

    func testPopoverDisableUsesControllerWithoutPreflightAndAcceptsSaveFailure() throws {
        let harness = PopoverHarness(settings: try appTestSettings())
        let controls = harness.controller
        controls.enableSwitch.state = .off

        controls.enabledSwitchDidChange()

        XCTAssertEqual(harness.log.values, ["setEnabled(false)", "render"])
        XCTAssertEqual(harness.engine.enabledValues, [false])
        XCTAssertEqual(harness.engine.appliedSettings, [])
        let firstLog = harness.log.values
        controls.enabledSwitchDidChange()
        XCTAssertEqual(harness.log.values, firstLog)

        let failed = PopoverHarness(settings: try appTestSettings())
        failed.engine.applyPersistenceError = .saveFailed("disable save failed")
        failed.controller.enableSwitch.state = .off
        failed.controller.enabledSwitchDidChange()

        XCTAssertFalse(failed.engine.state.settings.isEnabled)
        XCTAssertEqual(failed.engine.state.persistenceError, .saveFailed("disable save failed"))
        XCTAssertEqual(failed.log.values, ["setEnabled(false)", "render"])
    }

    func testPopoverFailedEnableSaveRevertsSwitchAndReadoutAfterRender() {
        let harness = PopoverHarness()
        harness.engine.applyPersistenceError = .saveFailed("enable save failed")
        let controls = harness.controller
        controls.enableSwitch.state = .on

        controls.enabledSwitchDidChange()

        XCTAssertEqual(harness.log.values, ["preflight", "setEnabled(true)", "render"])
        XCTAssertFalse(harness.engine.state.settings.isEnabled)
        XCTAssertEqual(harness.engine.state.persistenceError, .saveFailed("enable save failed"))

        let presentation = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: true,
            cleanupIssues: [:]
        )
        controls.render(presentation, statusItemImage: NSImage(), isEnabled: false)

        XCTAssertEqual(controls.enableSwitch.state, .off)
        XCTAssertEqual(controls.runtimeTextLabel.stringValue, "Mouser: disabled")
    }

    func testPopoverLatestSaveUsesCurrentEngineIntent() throws {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        setValidPopoverDraft(harness)
        harness.engine.setEnabled(true)

        controls.save()

        let expected = try appTestSettings(
            idleThreshold: 30,
            dailyPause: try appTestPause(),
            weekends: true,
            host: "vpn.internal.example"
        )
        XCTAssertEqual(harness.engine.appliedSettings, [expected])
        XCTAssertEqual(controls.selectedSection, .status)
    }


    func testPopoverStatusPrivacyActionAppearsWhenAccessChangeIsNeeded() throws {
        let harness = PopoverHarness(settings: try appTestSettings())
        let controls = harness.controller
        XCTAssertTrue(controls.statusOpenPrivacySettingsButton.isHidden)

        harness.engine.state.nativeActionError = .permissionDenied
        let denied = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: nil,
            cleanupIssues: [:]
        )
        controls.render(denied, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertFalse(controls.statusOpenPrivacySettingsButton.isHidden)
        XCTAssertEqual(controls.statusOpenPrivacySettingsButton.title, "Open Privacy Settings")
        XCTAssertTrue(controls.statusOpenPrivacySettingsButton.target === controls)
        XCTAssertEqual(
            controls.statusOpenPrivacySettingsButton.action,
            #selector(MenuPopoverViewController.openPrivacySettings)
        )
        XCTAssertFalse(controls.statusOpenPrivacySettingsButton.refusesFirstResponder)
        XCTAssertFalse(controls.statusOpenPrivacySettingsButton.accessibilityHelp()?.isEmpty ?? true)

        harness.engine.state.nativeActionError = nil
        let granted = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: true,
            cleanupIssues: [:]
        )
        controls.render(granted, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertTrue(controls.statusOpenPrivacySettingsButton.isHidden)

        controls.render(denied, statusItemImage: NSImage(), isEnabled: true)
        controls.showStatus()
        harness.urlOpener.result = false
        controls.openPrivacySettings()

        XCTAssertEqual(harness.urlOpener.openedURLs.map(\.absoluteString), [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ])
        XCTAssertEqual(harness.log.values, ["open", "render"])
        XCTAssertTrue(
            controls.statusPrivacySettingsFailureLabel.stringValue.contains("System & App Protection Override")
        )
        XCTAssertFalse(controls.statusPrivacySettingsFailureLabel.isHiddenOrHasHiddenAncestor)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverStatusPrivacyActionTracksBothGrantAndDenialOrderings() throws {
        let harness = PopoverHarness(settings: try appTestSettings(), preflightResults: [true])
        let controls = harness.controller
        controls.checkEventAccess()
        let granted = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        XCTAssertEqual(granted.eventAccessText, "Event access preflight: granted")
        controls.render(granted, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertTrue(controls.statusOpenPrivacySettingsButton.isHidden)

        harness.engine.state.nativeEvaluationSequence += 1
        harness.engine.state.nativeActionError = .permissionDenied
        harness.controllerHarness.controller.render()
        let denied = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        XCTAssertTrue(denied.eventAccessText.contains("Event access preflight: granted"))
        XCTAssertTrue(denied.eventAccessText.contains("Last engine activity: event access denied"))
        controls.render(denied, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertFalse(controls.statusOpenPrivacySettingsButton.isHidden)

        controls.checkEventAccess()
        let freshGrant = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        controls.render(freshGrant, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertTrue(controls.statusOpenPrivacySettingsButton.isHidden)

        harness.controllerHarness.controller.render()
        let unchangedState = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        controls.render(unchangedState, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertTrue(controls.statusOpenPrivacySettingsButton.isHidden)

        harness.engine.state.nativeEvaluationSequence += 1
        harness.engine.state.nativeActionError = nil
        harness.engine.state.nativeActionError = .permissionDenied
        harness.controllerHarness.controller.render()
        let repeatedDenial = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        controls.render(repeatedDenial, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertFalse(controls.statusOpenPrivacySettingsButton.isHidden)
        assertNoPopoverEngineWrite(harness)
    }

    func testReviewUI001NewerPostedEvaluationInvalidatesCachedDeniedPreflight() throws {
        let harness = PopoverHarness(settings: try appTestSettings(), preflightResults: [false])
        let controls = harness.controller
        controls.checkEventAccess()
        let denied = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        XCTAssertEqual(denied.eventAccessText, "Event access preflight: denied")
        controls.render(denied, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertFalse(controls.statusOpenPrivacySettingsButton.isHidden)

        harness.engine.state.nativeEvaluationSequence += 1
        harness.engine.state.nativeActionError = nil
        harness.engine.state.lastNativeActionResult = .posted(at: appTestDate())
        harness.controllerHarness.controller.render()

        let current = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        XCTAssertEqual(current.lastActivityText, "Last activity call: 2026-12-19 12:00:00 UTC")
        XCTAssertEqual(current.eventAccessText, "Event access: not checked")
        XCTAssertFalse(current.eventAccessText.contains("denied"))
        controls.render(current, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertTrue(controls.statusOpenPrivacySettingsButton.isHidden)
        XCTAssertEqual(harness.log.values, ["preflight", "render", "render"])
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverStatusPrivacyActionAndInstructionsRecalculateSize() throws {
        let harness = PopoverHarness(settings: try appTestSettings())
        let controls = harness.controller
        controls.showStatus()
        let unchecked = AppPresentation.make(state: harness.engine.state, eventAccess: nil, cleanupIssues: [:])
        controls.render(unchecked, statusItemImage: NSImage(), isEnabled: true)
        let hiddenSize = controls.preferredContentSize
        var callbackSizes: [NSSize] = []
        controls.onPreferredContentSizeChange = { callbackSizes.append($0) }

        let denied = AppPresentation.make(state: harness.engine.state, eventAccess: false, cleanupIssues: [:])
        controls.render(denied, statusItemImage: NSImage(), isEnabled: true)
        let actionSize = measuredPopoverSize(controls)
        XCTAssertGreaterThan(actionSize.height, hiddenSize.height)
        assertLatePopoverSize(controls, equals: actionSize, callbackSizes: callbackSizes)

        let granted = AppPresentation.make(state: harness.engine.state, eventAccess: true, cleanupIssues: [:])
        controls.render(granted, statusItemImage: NSImage(), isEnabled: true)
        XCTAssertEqual(controls.preferredContentSize.height, hiddenSize.height)
        assertLatePopoverSize(controls, equals: hiddenSize, callbackSizes: callbackSizes)

        controls.render(denied, statusItemImage: NSImage(), isEnabled: true)
        harness.urlOpener.result = false
        controls.openPrivacySettings()
        let instructionsSize = measuredPopoverSize(controls)
        XCTAssertGreaterThan(instructionsSize.height, actionSize.height)
        XCTAssertFalse(controls.statusPrivacySettingsFailureLabel.isHiddenOrHasHiddenAncestor)
        assertLatePopoverSize(controls, equals: instructionsSize, callbackSizes: callbackSizes)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverEmptyOptionalLabelsCollapseAndLateTextRestoresHeight() throws {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.prepareForPopover()
        let emptyPresentation = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: nil,
            cleanupIssues: [:]
        )
        controls.render(emptyPresentation, statusItemImage: NSImage(), isEnabled: false)

        for label in [
            controls.vpnCompletionTextLabel, controls.persistenceTextLabel,
            controls.userActivityCleanupTextLabel, controls.cleanupTextLabel
        ] {
            XCTAssertTrue(label.isHidden, label.accessibilityHelp() ?? "Status optional label")
        }
        let emptyStatusHeight = controls.preferredContentSize.height

        harness.engine.state.persistenceError = .saveFailed("disk full")
        let errorPresentation = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: nil,
            cleanupIssues: [:]
        )
        controls.render(errorPresentation, statusItemImage: NSImage(), isEnabled: false)
        XCTAssertFalse(controls.persistenceTextLabel.isHidden)
        XCTAssertGreaterThan(controls.preferredContentSize.height, emptyStatusHeight)

        controls.render(emptyPresentation, statusItemImage: NSImage(), isEnabled: false)
        XCTAssertTrue(controls.persistenceTextLabel.isHidden)
        XCTAssertEqual(controls.preferredContentSize.height, emptyStatusHeight)

        controls.showSettings()
        for label in [
            controls.vpnHostErrorLabel, controls.idleErrorLabel, controls.dailyPauseErrorLabel,
            controls.persistenceErrorLabel, controls.saveStatusLabel, controls.privacySettingsFailureLabel
        ] {
            XCTAssertTrue(label.isHidden, label.accessibilityHelp() ?? "Settings optional label")
        }
        let emptySettingsHeight = controls.preferredContentSize.height

        controls.vpnHostField.stringValue = "two hosts"
        controls.save()
        XCTAssertFalse(controls.vpnHostErrorLabel.isHidden)
        XCTAssertGreaterThan(controls.preferredContentSize.height, emptySettingsHeight)

        controls.resetToCurrent()
        XCTAssertTrue(controls.vpnHostErrorLabel.isHidden)
        XCTAssertEqual(controls.preferredContentSize.height, emptySettingsHeight)
    }

    func testPopoverPermissionActionsRouteThroughControllerUsingFakesOnly() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()

        controls.checkEventAccess()

        XCTAssertEqual(harness.log.values, ["preflight", "render"])
        XCTAssertEqual(
            harness.controllerHarness.menuBarView.renderedPresentation?.eventAccessText,
            "Event access preflight: granted"
        )
        assertNoPopoverEngineWrite(harness)

        harness.urlOpener.result = false
        controls.openPrivacySettings()

        XCTAssertEqual(harness.urlOpener.openedURLs.map(\.absoluteString), [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ])
        XCTAssertEqual(harness.log.values, ["preflight", "render", "open", "render"])
        XCTAssertTrue(
            harness.controllerHarness.menuBarView.privacySettingsFailureText?
                .contains("System & App Protection Override") ?? false
        )
        XCTAssertTrue(
            controls.privacySettingsFailureLabel.stringValue.contains("System & App Protection Override")
        )
        XCTAssertTrue(controls.privacySettingsFailureLabel.stringValue.contains("Privacy & Security > Accessibility"))
        XCTAssertFalse(controls.privacySettingsFailureLabel.stringValue.contains("opened successfully"))
        XCTAssertNotNil(controls.privacySettingsFailureLabel.superview)
        XCTAssertFalse(controls.privacySettingsFailureLabel.isHiddenOrHasHiddenAncestor)
        assertNoPopoverEngineWrite(harness)
    }

    func testReviewUI002SettingsPermissionAccessControlRoutesOneRequestWithoutEngineWrites() throws {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        func buttons(in view: NSView) -> [NSButton] {
            view.subviews.flatMap { subview -> [NSButton] in
                var matches = buttons(in: subview)
                if let button = subview as? NSButton {
                    matches.insert(button, at: 0)
                }
                return matches
            }
        }
        let settingsButtons = buttons(in: controls.settingsView)
        for title in ["Check Event Access", "Open Privacy Settings"] {
            let button = try XCTUnwrap(settingsButtons.first { $0.title == title })
            XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        }

        let permissionButtons = settingsButtons.filter { $0.title == "Permission Access..." }
        XCTAssertEqual(permissionButtons.count, 1)
        guard permissionButtons.count == 1, let button = permissionButtons.first else {
            return
        }
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(button.target === controls)
        XCTAssertEqual(button.action, NSSelectorFromString("requestPermissionAccess"))

        let target = try XCTUnwrap(button.target as? NSObject)
        _ = target.perform(button.action, with: button)

        XCTAssertEqual(harness.log.values, ["request", "render"])
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverPrivacyFailureRecalculatesSizeAfterInstructionsWithoutAccessWork() {
        let harness = PopoverHarness()
        harness.urlOpener.result = false
        let controls = harness.controller
        controls.showSettings()
        let initialSize = controls.preferredContentSize
        var callbackSizes: [NSSize] = []
        var callbackInstructions: [String] = []
        var callbackLogs: [[String]] = []
        controls.onPreferredContentSizeChange = { size in
            callbackSizes.append(size)
            callbackInstructions.append(controls.privacySettingsFailureLabel.stringValue)
            callbackLogs.append(harness.log.values)
        }

        controls.openPrivacySettings()

        let expectedSize = measuredPopoverSize(controls)
        XCTAssertGreaterThan(expectedSize.height, initialSize.height)
        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertEqual(
            controls.privacySettingsFailureLabel.stringValue,
            AppSupportConfiguration.privacySettingsManualInstructions
        )
        XCTAssertFalse(controls.privacySettingsFailureLabel.isHiddenOrHasHiddenAncestor)
        assertLatePopoverSize(controls, equals: expectedSize, callbackSizes: callbackSizes)
        XCTAssertEqual(callbackInstructions.last, AppSupportConfiguration.privacySettingsManualInstructions)
        XCTAssertEqual(harness.log.values, ["open", "render"])
        XCTAssertEqual(callbackLogs.last, ["open", "render"])
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverQuitRoutesExistingShutdownSequenceAndCommandQ() throws {
        let harness = PopoverHarness(settings: try appTestSettings())
        let controls = harness.controller

        XCTAssertEqual(controls.quitButton.keyEquivalent, "q")
        XCTAssertEqual(controls.quitButton.keyEquivalentModifierMask, .command)
        XCTAssertTrue(controls.quitButton.target === controls)
        XCTAssertEqual(controls.quitButton.action, #selector(MenuPopoverViewController.quit))

        controls.quit()
        controls.quit()

        XCTAssertEqual(harness.engine.shutdownCount, 1)
        XCTAssertEqual(harness.controllerHarness.wake.teardownCount, 1)
        XCTAssertEqual(harness.log.values, ["shutdown", "wakeTeardown", "terminate"])
        XCTAssertTrue(harness.engine.state.settings.isEnabled)
    }

    func testPopoverAcceptsIPv4HostnameIPv6AndEmptyHosts() throws {
        for host in ["192.0.2.1", "vpn.internal.example", "2001:db8::1", ""] {
            let harness = PopoverHarness()
            harness.controller.selectedSection = .settings
            harness.controller.vpnHostField.stringValue = host

            harness.controller.save()

            let expected = try appTestSettings(isEnabled: false, host: host.isEmpty ? nil : host)
            XCTAssertEqual(harness.engine.appliedSettings, [expected], host)
            XCTAssertEqual(harness.controller.selectedSection, .status, host)
        }
    }

    func testPopoverRejectsEveryInvalidHostClassAtomically() {
        let invalidHosts = [
            " ", "two hosts", "vpn.internal\tbad", "vpn.internal\nbad", "-f",
            "https://vpn.internal.example", "vpn.internal.example/path",
            "vpn\u{0}internal", "vpn\u{7}internal", " vpn.internal", "vpn.internal "
        ]

        for host in invalidHosts {
            let harness = PopoverHarness()
            let controls = harness.controller
            controls.showSettings()
            controls.vpnHostField.stringValue = host

            controls.save()

            XCTAssertEqual(controls.selectedSection, .settings)
            XCTAssertFalse(controls.settingsView.isHidden)
            XCTAssertEqual(controls.vpnHostField.stringValue, host)
            XCTAssertFalse(controls.vpnHostErrorLabel.stringValue.isEmpty, host.debugDescription)
            XCTAssertFalse(controls.vpnHostErrorLabel.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(harness.alert.messages.count, 1)
            XCTAssertEqual(harness.alert.accessibilityMessages.count, 1)
            assertNoPopoverEngineWrite(harness)
        }
    }

    func testPopoverIdleRejectsEmptyNonnumericNonfiniteZeroAndNegativeInput() {
        for input in ["", "abc", "nan", "inf", "-inf", "1e309", "0", "-1"] {
            let harness = PopoverHarness()
            let controls = harness.controller
            controls.showSettings()
            controls.idleEnabledCheckbox.state = .on
            controls.idleThresholdField.stringValue = input

            controls.save()

            XCTAssertEqual(controls.selectedSection, .settings)
            XCTAssertEqual(controls.idleThresholdField.stringValue, input)
            XCTAssertTrue(controls.idleErrorLabel.stringValue.contains("nonPositiveIdleThreshold"))
            XCTAssertEqual(harness.alert.accessibilityMessages.count, 1)
            assertNoPopoverEngineWrite(harness)
        }
    }

    func testPopoverIdleAcceptsPositiveFiniteSecondsWithoutNewMaximum() throws {
        for (input, expectedValue) in [("0.001", 0.001), ("30", 30.0), ("1e308", 1e308)] {
            let harness = PopoverHarness()
            let controls = harness.controller
            controls.showSettings()
            controls.idleEnabledCheckbox.state = .on
            controls.idleThresholdField.stringValue = input

            controls.save()

            let expected = try appTestSettings(isEnabled: false, idleThreshold: expectedValue)
            XCTAssertEqual(harness.engine.appliedSettings, [expected])
            XCTAssertEqual(controls.idleErrorLabel.stringValue, "")
            XCTAssertEqual(controls.selectedSection, .status)
        }
    }

    func testPopoverDailyAcceptsSameDayAndOvernightAndRejectsEqualEndpoints() throws {
        for (start, end) in [("09:00", "17:00"), ("22:00", "02:00")] {
            let harness = PopoverHarness()
            harness.controller.selectedSection = .settings
            setValidPopoverDraft(harness, start: start, end: end)

            harness.controller.save()

            let expected = try appTestSettings(
                isEnabled: false,
                idleThreshold: 30,
                dailyPause: try appTestPause(start, end),
                weekends: true,
                host: "vpn.internal.example"
            )
            XCTAssertEqual(harness.engine.appliedSettings, [expected])
            XCTAssertEqual(harness.controller.selectedSection, .status)
        }

        for time in ["09:00", "22:00"] {
            let harness = PopoverHarness()
            harness.controller.selectedSection = .settings
            setValidPopoverDraft(harness, start: time, end: time)

            harness.controller.save()

            XCTAssertEqual(harness.controller.selectedSection, .settings)
            XCTAssertTrue(harness.controller.dailyPauseErrorLabel.stringValue.contains("identicalEndpoints"))
            assertNoPopoverEngineWrite(harness)
        }
    }

    func testPopoverDailyRejectsEveryMalformedTimeClassOnEitherField() {
        let invalidValues = [
            "", "0:00", "00:0", "0000", "00;00", "aa:bb", "24:00", "00:60", "-1:00",
            "00:00x", "00:00 ", "00:00\n", "００:００"
        ]

        for value in invalidValues {
            for invalidStart in [true, false] {
                let harness = PopoverHarness()
                let controls = harness.controller
                controls.showSettings()
                controls.dailyPauseEnabledCheckbox.state = .on
                controls.dailyStartField.stringValue = invalidStart ? value : "09:00"
                controls.dailyEndField.stringValue = invalidStart ? "17:00" : value

                controls.save()

                XCTAssertEqual(controls.selectedSection, .settings)
                XCTAssertEqual(controls.dailyStartField.stringValue, invalidStart ? value : "09:00")
                XCTAssertEqual(controls.dailyEndField.stringValue, invalidStart ? "17:00" : value)
                XCTAssertFalse(controls.dailyPauseErrorLabel.stringValue.isEmpty, value.debugDescription)
                assertNoPopoverEngineWrite(harness)
            }
        }
    }

    func testPopoverDisabledOptionalValuesDiscardHiddenSelections() throws {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        controls.vpnHostField.stringValue = ""
        controls.idleEnabledCheckbox.state = .off
        controls.idleThresholdField.stringValue = "30"
        controls.dailyPauseEnabledCheckbox.state = .off
        controls.dailyStartField.stringValue = "22:00"
        controls.dailyEndField.stringValue = "02:00"
        controls.weekendPauseCheckbox.state = .on

        controls.save()

        let expected = try appTestSettings(isEnabled: false, weekends: true)
        XCTAssertEqual(harness.engine.appliedSettings, [expected])
        XCTAssertEqual(controls.selectedSection, .status)
    }

    func testPopoverInvalidFieldMakesWholeEditAtomic() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        setValidPopoverDraft(harness, idle: "bad")

        controls.save()

        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertEqual(controls.vpnHostField.stringValue, "vpn.internal.example")
        XCTAssertEqual(controls.idleThresholdField.stringValue, "bad")
        XCTAssertEqual(controls.dailyStartField.stringValue, "22:00")
        XCTAssertEqual(controls.dailyEndField.stringValue, "02:00")
        XCTAssertFalse(controls.idleErrorLabel.stringValue.isEmpty)
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverValidationFailureRecalculatesSizeAfterMessage() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.showSettings()
        setValidPopoverDraft(harness, host: "two hosts " + String(repeating: "x", count: 80))
        let initialSize = controls.preferredContentSize
        var callbackSizes: [NSSize] = []
        var callbackMessages: [String] = []
        controls.onPreferredContentSizeChange = { size in
            callbackSizes.append(size)
            callbackMessages.append(controls.vpnHostErrorLabel.stringValue)
        }

        controls.save()

        let expectedSize = measuredPopoverSize(controls)
        XCTAssertGreaterThan(expectedSize.height, initialSize.height)
        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertTrue(controls.vpnHostErrorLabel.stringValue.contains("invalidVPNHost"))
        assertLatePopoverSize(controls, equals: expectedSize, callbackSizes: callbackSizes)
        XCTAssertEqual(callbackMessages.last, controls.vpnHostErrorLabel.stringValue)
        XCTAssertEqual(harness.alert.messages, [controls.vpnHostErrorLabel.stringValue])
        XCTAssertEqual(harness.log.values, [])
        assertNoPopoverEngineWrite(harness)
    }

    func testPopoverPersistenceFailureStaysSettingsWithoutSavedSuccess() {
        let reason = "disk full " + String(repeating: "while writing the current settings ", count: 8)
        let harness = PopoverHarness()
        harness.engine.applyPersistenceError = .saveFailed(reason)
        let controls = harness.controller
        controls.showSettings()
        setValidPopoverDraft(harness)
        let initialSize = controls.preferredContentSize
        var callbackSizes: [NSSize] = []
        var callbackErrors: [String] = []
        var callbackStatuses: [String] = []
        var callbackLogs: [[String]] = []
        controls.onPreferredContentSizeChange = { size in
            callbackSizes.append(size)
            callbackErrors.append(controls.persistenceErrorLabel.stringValue)
            callbackStatuses.append(controls.saveStatusLabel.stringValue)
            callbackLogs.append(harness.log.values)
        }

        controls.save()

        let expectedSize = measuredPopoverSize(controls)
        XCTAssertGreaterThan(expectedSize.height, initialSize.height)
        XCTAssertEqual(harness.log.values, ["apply", "render"])
        XCTAssertEqual(controls.selectedSection, .settings)
        XCTAssertTrue(controls.persistenceErrorLabel.stringValue.contains(reason))
        XCTAssertEqual(controls.saveStatusLabel.stringValue, "Settings were not saved")
        XCTAssertNotEqual(controls.saveStatusLabel.stringValue, "Settings saved")
        assertLatePopoverSize(controls, equals: expectedSize, callbackSizes: callbackSizes)
        XCTAssertEqual(callbackErrors.last, controls.persistenceErrorLabel.stringValue)
        XCTAssertEqual(callbackStatuses.last, "Settings were not saved")
        XCTAssertEqual(callbackLogs.last, ["apply", "render"])
        XCTAssertEqual(harness.engine.appliedSettings.count, 1)
        XCTAssertEqual(harness.engine.enabledValues, [])
    }

    func testPopoverContentSizeStartsNonZeroAndTracksSections() {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.render(
            AppPresentation.make(state: EngineState(), eventAccess: nil, cleanupIssues: [:]),
            statusItemImage: NSImage(),
            isEnabled: false
        )

        XCTAssertEqual(controls.preferredContentSize.width, 420)
        XCTAssertGreaterThan(controls.preferredContentSize.height, 0)
        XCTAssertEqual(controls.view.frame.width, 420)
        XCTAssertEqual(controls.view.frame.height, controls.preferredContentSize.height)
        let statusHeight = controls.preferredContentSize.height

        controls.showSettings()

        XCTAssertEqual(controls.preferredContentSize.width, 420)
        XCTAssertGreaterThan(controls.preferredContentSize.height, statusHeight)
        XCTAssertEqual(controls.view.frame.width, 420)
        XCTAssertEqual(controls.view.frame.height, controls.preferredContentSize.height)

        controls.showStatus()

        XCTAssertEqual(controls.preferredContentSize.width, 420)
        XCTAssertEqual(controls.preferredContentSize.height, statusHeight)
        XCTAssertEqual(controls.view.frame.height, statusHeight)
    }

    func testPopoverStatusShowsUserActivityCleanupFailure() throws {
        let reason = "release failed: declaration still active"
        var state = EngineState(settings: try appTestSettings())
        state.userActivityCleanupError = .userActivityReleaseFailed(reason)
        let presentation = AppPresentation.make(state: state, eventAccess: nil, cleanupIssues: [:])
        let controls = PopoverHarness().controller

        controls.render(presentation, statusItemImage: NSImage(), isEnabled: true)

        let serviceText = controls.servicesSection.arrangedSubviews.compactMap {
            ($0 as? NSTextField)?.stringValue
        }.joined(separator: "\n")
        XCTAssertEqual(controls.selectedSection, .status)
        XCTAssertFalse(controls.statusView.isHidden)
        XCTAssertTrue(controls.userActivityCleanupTextLabel.isDescendant(of: controls.servicesSection))
        XCTAssertFalse(controls.userActivityCleanupTextLabel.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(controls.userActivityCleanupTextLabel.stringValue, presentation.userActivityCleanupText)
        XCTAssertTrue(controls.userActivityCleanupTextLabel.stringValue.contains(reason))
        XCTAssertTrue(serviceText.contains(presentation.userActivityCleanupText))
    }

    func testPopoverRenderSynchronizesSettingsPermissionAfterEnableWithoutCheck() throws {
        let harness = PopoverHarness()
        let controls = harness.controller
        controls.enableSwitch.state = .on
        controls.enabledSwitchDidChange()

        let afterEnable = harness.log.values
        XCTAssertEqual(afterEnable, ["preflight", "setEnabled(true)", "render"])
        let granted = try XCTUnwrap(harness.controllerHarness.menuBarView.renderedPresentation)
        XCTAssertEqual(granted.eventAccessText, "Event access preflight: granted")
        controls.render(
            granted,
            statusItemImage: harness.controllerHarness.menuBarView.statusItemImage,
            isEnabled: true
        )
        XCTAssertEqual(controls.eventAccessTextLabel.stringValue, granted.eventAccessText)

        controls.showSettings()

        XCTAssertEqual(controls.eventAccessLabel.stringValue, granted.eventAccessText)
        XCTAssertEqual(controls.eventAccessLabel.stringValue, controls.eventAccessTextLabel.stringValue)
        XCTAssertFalse(controls.eventAccessLabel.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(harness.log.values, afterEnable)

        harness.engine.state.nativeActionError = .permissionDenied
        let denial = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: true,
            cleanupIssues: [:]
        )
        controls.render(denial, statusItemImage: NSImage(), isEnabled: true)

        XCTAssertTrue(controls.eventAccessLabel.stringValue.contains("Last engine activity: event access denied"))
        XCTAssertEqual(controls.eventAccessLabel.stringValue, denial.eventAccessText)
        XCTAssertEqual(controls.eventAccessTextLabel.stringValue, denial.eventAccessText)
        XCTAssertEqual(harness.log.values, afterEnable)
    }

    func testIndicatorImageResolvesDynamicColorsInLightAndDarkAppearances() throws {
        let view = MenuBarView()

        for appearance in try [
            XCTUnwrap(NSAppearance(named: .aqua)),
            XCTUnwrap(NSAppearance(named: .darkAqua))
        ] {
            let bitmap = try withDrawingAppearance(appearance) {
                Result { try self.bitmap(from: view.statusItemImage) }
            }.get()
            try withDrawingAppearance(appearance) {
                Result {
                    try assertMouseImage(view.statusItemImage, statusColor: .systemGray)
                }
            }.get()
        }
    }
}
