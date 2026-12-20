import XCTest
@testable import MouserAppSupport

final class AppSupportSourceContractTests: XCTestCase {
    private func repositoryRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repositoryRoot().appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func matchCount(_ pattern: String, in body: String) throws -> Int {
        let expression = try NSRegularExpression(pattern: pattern)
        return expression.matches(in: body, range: NSRange(body.startIndex..., in: body)).count
    }

        private func swiftFiles(_ relativePath: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: repositoryRoot().appendingPathComponent(relativePath),
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
    }

    func testCompositionRefreshesStatusButtonImageAndLabelFromOneRenderPath() throws {
        let productionSource = try source("Sources/MouserAppSupport/MouserAppSupport.swift")
        XCTAssertEqual(
            try matchCount(#"NSStatusBar\.system\.statusItem\(withLength:"#, in: productionSource),
            1,
            "Only one status item may be created."
        )
        XCTAssertEqual(
            try matchCount(#"(?m)^[ \t]*private let statusItem: NSStatusItem[ \t]*$"#, in: productionSource),
            1,
            "The delegate must remain the sole production owner."
        )

        let controllerStart = try XCTUnwrap(productionSource.range(of: "let controller = MouserAppController("))
        let renderStart = try XCTUnwrap(
            productionSource.range(of: "onRender: {", range: controllerStart.upperBound..<productionSource.endIndex)
        )
        let renderEnd = try XCTUnwrap(
            productionSource.range(of: "onShowSettings:", range: renderStart.upperBound..<productionSource.endIndex)
        )
        let renderClosure = String(productionSource[renderStart.lowerBound..<renderEnd.lowerBound])
        let assignments = [
            #"[A-Za-z_][A-Za-z0-9_]*\??\.button\?\.image\s*=\s*menuBarView\.statusItemImage"#,
            #"[A-Za-z_][A-Za-z0-9_]*\??\.button\?\.setAccessibilityLabel\(menuBarView\.statusItemAccessibilityLabel\)"#
        ]

        for pattern in assignments {
            XCTAssertEqual(try matchCount(pattern, in: productionSource), 1, pattern)
            XCTAssertEqual(try matchCount(pattern, in: renderClosure), 1, pattern)
        }
    }

    func testStatusButtonUsesImageOnlyRenderingAndRetainsAccessibilityLabel() throws {
        let productionSource = try source("Sources/MouserAppSupport/MouserAppSupport.swift")
        let controllerStart = try XCTUnwrap(productionSource.range(of: "let controller = MouserAppController("))
        let renderStart = try XCTUnwrap(
            productionSource.range(of: "onRender: {", range: controllerStart.upperBound..<productionSource.endIndex)
        )
        let renderEnd = try XCTUnwrap(
            productionSource.range(of: "onShowSettings:", range: renderStart.upperBound..<productionSource.endIndex)
        )
        let renderClosure = String(productionSource[renderStart.lowerBound..<renderEnd.lowerBound])
        let imagePattern = #"weakStatusItem\?\.button\?\.image\s*=\s*menuBarView\.statusItemImage"#
        let titlePattern = "weakStatusItem\\?\\.button\\?\\.title\\s*=\\s*\"\""
        let labelPattern = #"weakStatusItem\?\.button\?\.setAccessibilityLabel\(menuBarView\.statusItemAccessibilityLabel\)"#

        for pattern in [imagePattern, titlePattern, labelPattern] {
            XCTAssertEqual(try matchCount(pattern, in: renderClosure), 1, pattern)
        }
        let image = try XCTUnwrap(renderClosure.range(of: "weakStatusItem?.button?.image ="))
        let title = try XCTUnwrap(renderClosure.range(of: "weakStatusItem?.button?.title ="))
        let label = try XCTUnwrap(renderClosure.range(of: "weakStatusItem?.button?.setAccessibilityLabel"))
        XCTAssertLessThan(image.lowerBound, title.lowerBound)
        XCTAssertLessThan(title.lowerBound, label.lowerBound)
        XCTAssertEqual(
            try matchCount("statusItem\\.button\\?\\.title\\s*=\\s*\"\"", in: productionSource),
            1,
            "Create the button without visible text."
        )
        XCTAssertFalse(productionSource.contains("statusItem.button?.title = \"Mouser\""))
    }

    func testSettingsUsesOneTransientPopoverWithStrongContentAndNoWindowOwner() throws {
        let compositionSource = try source("Sources/MouserAppSupport/MouserAppSupport.swift")

        for file in try swiftFiles("Sources/MouserAppSupport") {
            let settingsSource = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(settingsSource.contains("NSWindow" + "Controller"), file.lastPathComponent)
            XCTAssertFalse(settingsSource.contains("NSWindow" + "("), file.lastPathComponent)
            XCTAssertFalse(settingsSource.contains("SettingsWindow" + "Provider"), file.lastPathComponent)
        }
        XCTAssertFalse(compositionSource.contains("SettingsWindow" + "Provider"))
        XCTAssertEqual(try matchCount(#"NSPopover\("#, in: compositionSource), 1)
        XCTAssertEqual(
            try matchCount(#"(?m)^[ \t]*private let [A-Za-z_][A-Za-z0-9_]*: NSPopover[ \t]*$"#, in: compositionSource),
            1
        )
        XCTAssertEqual(try matchCount(#"\.behavior\s*=\s*\.transient"#, in: compositionSource), 1)
        XCTAssertEqual(try matchCount(#"MenuPopoverViewController\("#, in: compositionSource), 1)
        XCTAssertEqual(
            try matchCount(#"(?m)^[ \t]*private let [A-Za-z_][A-Za-z0-9_]*: MenuPopoverViewController[ \t]*$"#, in: compositionSource),
            1
        )
        XCTAssertEqual(
            try matchCount(#"(?m)^[ \t]*private weak var [A-Za-z_][A-Za-z0-9_]*: MenuPopoverViewController"#, in: compositionSource),
            0
        )
        XCTAssertEqual(try matchCount(#"\.contentViewController\s*="#, in: compositionSource), 1)
        XCTAssertEqual(try matchCount(#"statusItem\.menu\s*=\s*nil"#, in: compositionSource), 1)
        XCTAssertFalse(compositionSource.contains("statusItem.menu = menuBarView.menu"))
        XCTAssertEqual(
            try matchCount(#"statusItem\.button\?\.action\s*=\s*#selector\(showPopover\)"#, in: compositionSource),
            1
        )
        XCTAssertEqual(try matchCount(#"\.show\(relativeTo:"#, in: compositionSource), 1)

        let presentationStart = try XCTUnwrap(compositionSource.range(of: "func showPopover("))
        let presentationEnd = try XCTUnwrap(
            compositionSource.range(of: "\n    }", range: presentationStart.upperBound..<compositionSource.endIndex)
        )
        let presentationPath = compositionSource[presentationStart.lowerBound..<presentationEnd.lowerBound]
        let prepare = try XCTUnwrap(presentationPath.range(of: "prepareForPopover()"))
        let show = try XCTUnwrap(presentationPath.range(of: ".show(relativeTo:"))
        XCTAssertLessThan(prepare.lowerBound, show.lowerBound)
    }

    func testPopoverContentSizeCompositionPropagatesInitialAndSectionChanges() throws {
        let compositionSource = try source("Sources/MouserAppSupport/MouserAppSupport.swift")
        let controllerSource = try source("Sources/MouserAppSupport/MenuBarView.swift")
        let popoverStart = try XCTUnwrap(compositionSource.range(of: "        let newPopover = NSPopover()"))
        let popoverEnd = try XCTUnwrap(
            compositionSource.range(
                of: "        statusItem = NSStatusBar.system",
                range: popoverStart.upperBound..<compositionSource.endIndex
            )
        )
        let popoverSetup = String(compositionSource[popoverStart.lowerBound..<popoverEnd.lowerBound])

        XCTAssertTrue(popoverSetup.contains("newPopover.contentViewController = popoverContentController"))
        XCTAssertTrue(
            popoverSetup.contains("newPopover.contentSize = popoverContentController.preferredContentSize"),
            "Set the initial popover size from the content controller."
        )
        XCTAssertTrue(
            popoverSetup.contains("popoverContentController.onPreferredContentSizeChange = {"),
            "Connect the size-change callback before showing the popover."
        )
        XCTAssertTrue(
            popoverSetup.contains("newPopover?.contentSize = size"),
            "Apply each preferred size change to the existing popover."
        )

        let updateStart = try XCTUnwrap(controllerSource.range(of: "    private func updateContentSize() {"))
        let updateEnd = try XCTUnwrap(
            controllerSource.range(of: "\n    }", range: updateStart.upperBound..<controllerSource.endIndex)
        )
        let updateBody = String(controllerSource[updateStart.lowerBound..<updateEnd.lowerBound])
        XCTAssertTrue(updateBody.contains("preferredContentSize = size"))
        XCTAssertTrue(
            updateBody.contains("onPreferredContentSizeChange?(size)"),
            "Notify the composition after each section size change."
        )
    }

    func testIndicatorDrawingAndInteractionAvoidCachedSpritesAndEventMonitors() throws {
        let menuBarSource = try source("Sources/MouserAppSupport/MenuBarView.swift")
        XCTAssertTrue(menuBarSource.contains("drawing" + "Handler"))
        XCTAssertFalse(menuBarSource.contains("NS" + "Image(named:"))

        for file in try swiftFiles("Sources/MouserAppSupport") {
            let body = try String(contentsOf: file, encoding: .utf8)
            for token in [
                "WK" + "WebView", "NS" + "GestureRecognizer",
                "NSE" + "vent.addGlobalEventMonitor", "NSE" + "vent.addLocalEventMonitor"
            ] {
                XCTAssertFalse(body.contains(token), file.lastPathComponent)
            }
        }
    }

    func testOnlyProductionCompositionReferencesNSStatusBarOrNSStatusItem() throws {
        var files = try swiftFiles("Sources/MouserAppSupport")
        files.append(repositoryRoot().appendingPathComponent("Sources/MouserApp/MouserApp.swift"))

        for file in files {
            let body = try String(contentsOf: file, encoding: .utf8)
            if file.lastPathComponent == "MouserAppSupport.swift" {
                XCTAssertTrue(body.contains("NS" + "StatusBar"), file.lastPathComponent)
                XCTAssertTrue(body.contains("NS" + "StatusItem"), file.lastPathComponent)
            } else {
                XCTAssertFalse(body.contains("NS" + "StatusBar"), file.lastPathComponent)
                XCTAssertFalse(body.contains("NS" + "StatusItem"), file.lastPathComponent)
            }
        }
    }

    func testOrdinaryTestsContainNoProductionCompositionOrLiveBackendCall() throws {
        let prohibited = [
            "NS" + "Application.shared",
            "NS" + "StatusBar",
            "NS" + "StatusItem",
            "NS" + "Workspace.shared",
            "Run" + "Loop",
            "CoreGraphics" + "EventBackend",
            "SystemIdle" + "Backend",
            "SystemSession" + "Backend",
            "SystemIOPMUser" + "ActivityBackend",
            "MouserProcess" + "ServiceFactory.make",
            "makeApplication" + "Delegate",
            "send" + "Action",
            "perform" + "Selector",
            ".show" + "()",
            ".run" + "()"
        ]

        let testFiles = try swiftFiles("Tests/MouserAppSupportTests")
        for file in testFiles {
            if file.lastPathComponent == "AppSupportSourceContractTests.swift" {
                continue
            }
            let body = try String(contentsOf: file, encoding: .utf8)
            for token in prohibited {
                XCTAssertFalse(body.contains(token), "\(file.lastPathComponent): \(token)")
            }
            let timerPattern = try NSRegularExpression(pattern: #"(?<![A-Za-z])Timer\("#)
            let range = NSRange(body.startIndex..., in: body)
            XCTAssertNil(timerPattern.firstMatch(in: body, range: range), file.lastPathComponent)
        }
    }

    func testProductionCompositionUsesStandardPreferencesAndExactPrivacyURL() throws {
        let productionSource = try source("Sources/MouserAppSupport/MouserAppSupport.swift")
        let delegateStart = try XCTUnwrap(
            productionSource.range(of: "private final class MouserApplicationDelegate")
        )
        let initializerStart = try XCTUnwrap(
            productionSource.range(of: "init(", range: delegateStart.lowerBound..<productionSource.endIndex)
        )
        let initializerEnd = try XCTUnwrap(
            productionSource.range(
                of: "        let eventAdapter =",
                range: initializerStart.upperBound..<productionSource.endIndex
            )
        )
        let initializer = String(productionSource[initializerStart.lowerBound..<initializerEnd.lowerBound])
        let commentPattern = try NSRegularExpression(pattern: #"(?s)/\*.*?\*/|//[^\n]*"#)
        let activeInitializer = commentPattern.stringByReplacingMatches(
            in: initializer,
            range: NSRange(initializer.startIndex..., in: initializer),
            withTemplate: ""
        )
        let activeRange = NSRange(activeInitializer.startIndex..., in: activeInitializer)
        let standardStorePattern = try NSRegularExpression(
            pattern: #"(?m)^[ \t]*let settingsStore = UserDefaultsSettingsStore\(defaults: \.standard\)[ \t]*$"#
        )
        let namedSuitePattern = try NSRegularExpression(pattern: #"UserDefaultsSettingsStore\(suiteName:"#)
        XCTAssertTrue(
            standardStorePattern.firstMatch(in: activeInitializer, range: activeRange) != nil
                && namedSuitePattern.firstMatch(in: activeInitializer, range: activeRange) == nil,
            "Production composition must use standard preferences and no UserDefaultsSettingsStore(suiteName:) construction."
        )
        XCTAssertEqual(
            AppSupportConfiguration.privacySettingsURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
    }
}
