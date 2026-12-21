import AppKit
import XCTest
@testable import MouserAppSupport

@MainActor
final class MenuPopoverLifecycleTests: XCTestCase {
    private final class RecordingPopover: NSPopover {
        var shownForTest = false
        var presentationCount = 0
        var presentationContentSize: NSSize?

        override var isShown: Bool {
            shownForTest
        }

        override func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
            presentationCount += 1
            presentationContentSize = contentSize
            shownForTest = true
        }
    }

    private func makeHarness() -> PopoverHarness {
        let harness = PopoverHarness()
        let presentation = AppPresentation.make(
            state: harness.engine.state,
            eventAccess: false,
            cleanupIssues: [:]
        )
        harness.controller.render(
            presentation,
            statusItemImage: harness.controllerHarness.menuBarView.statusItemImage,
            isEnabled: harness.engine.state.settings.isEnabled
        )
        return harness
    }

    private func assertHeaderFits(_ controller: MenuPopoverViewController, _ popover: NSPopover) {
        controller.view.layoutSubtreeIfNeeded()
        let visibleBounds = NSRect(origin: controller.view.frame.origin, size: popover.contentSize)
        let selectorBounds = controller.sectionControl.convert(controller.sectionControl.bounds, to: controller.view)
        let titleBounds = controller.titleLabel.convert(controller.titleLabel.bounds, to: controller.view)
        XCTAssertTrue(visibleBounds.contains(selectorBounds), "The selector must fit inside the popover content")
        XCTAssertTrue(visibleBounds.contains(titleBounds), "The title must fit inside the popover content")
    }

    func testPresentationSetsStatusSizeBeforeShowAndUpdatesTheVisibleSection() throws {
        let harness = makeHarness()
        var created: [RecordingPopover] = []
        let lifecycle = MenuPopoverLifecycle(
            contentViewController: harness.controller,
            positioningViewProvider: { NSView() },
            popoverFactory: {
                let popover = RecordingPopover()
                created.append(popover)
                return popover
            }
        )

        lifecycle.showContent()

        let popover = try XCTUnwrap(created.first)
        XCTAssertEqual(popover.presentationCount, 1)
        XCTAssertEqual(popover.presentationContentSize, harness.controller.preferredContentSize)
        assertHeaderFits(harness.controller, popover)
        let statusSize = popover.contentSize

        harness.controller.showSettings()
        lifecycle.showContent()

        XCTAssertLessThan(popover.contentSize.height, statusSize.height)
        XCTAssertEqual(created.count, 1, "Changing sections must not replace the visible popover")
        XCTAssertEqual(popover.presentationCount, 1)
    }

    func testReopenWaitsUntilAfterCloseAndUsesAFreshPopoverAtStatusSize() throws {
        let harness = makeHarness()
        var created: [RecordingPopover] = []
        let lifecycle = MenuPopoverLifecycle(
            contentViewController: harness.controller,
            positioningViewProvider: { NSView() },
            popoverFactory: {
                let popover = RecordingPopover()
                created.append(popover)
                return popover
            }
        )
        lifecycle.showContent()
        let first = try XCTUnwrap(created.first)
        harness.controller.showSettings()
        let settingsSize = first.contentSize
        let delegate: NSPopoverDelegate = lifecycle

        delegate.popoverWillClose?(Notification(name: NSPopover.willCloseNotification, object: first))
        lifecycle.showContent()

        XCTAssertEqual(harness.controller.selectedSection, .settings, "Do not change the closing content")
        XCTAssertEqual(first.presentationCount, 1, "Do not present again during closure")
        XCTAssertEqual(created.count, 1)

        first.shownForTest = false
        delegate.popoverDidClose?(Notification(name: NSPopover.didCloseNotification, object: first))
        let queueDrained = expectation(description: "Deferred reopen processed")
        DispatchQueue.main.async {
            queueDrained.fulfill()
        }
        wait(for: [queueDrained], timeout: 1)

        XCTAssertEqual(created.count, 2)
        let second = try XCTUnwrap(created.dropFirst().first, "Reopening must create a fresh popover")
        XCTAssertFalse(first === second, "A reopened popover needs fresh presentation state")
        XCTAssertNil(first.delegate)
        XCTAssertTrue(second.delegate === lifecycle)
        XCTAssertEqual(harness.controller.selectedSection, .status)
        XCTAssertEqual(second.presentationContentSize, harness.controller.preferredContentSize)
        XCTAssertGreaterThan(second.contentSize.height, settingsSize.height)
        assertHeaderFits(harness.controller, second)
        let sizeAtPresentation = second.presentationContentSize
        delegate.popoverDidShow?(Notification(name: NSPopover.didShowNotification, object: second))
        XCTAssertEqual(second.contentSize, sizeAtPresentation, "Do not resize after presentation")
    }
}
