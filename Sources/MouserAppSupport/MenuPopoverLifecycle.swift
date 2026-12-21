import AppKit

@MainActor
final class MenuPopoverLifecycle: NSObject, NSPopoverDelegate {
    private let contentViewController: MenuPopoverViewController
    private let positioningViewProvider: () -> NSView?
    private let popoverFactory: () -> NSPopover
    private var popover: NSPopover?
    private var isClosing = false
    private var reopenAfterClose = false

    init(
        contentViewController: MenuPopoverViewController,
        positioningViewProvider: @escaping () -> NSView?,
        popoverFactory: @escaping () -> NSPopover = { NSPopover() }
    ) {
        self.contentViewController = contentViewController
        self.positioningViewProvider = positioningViewProvider
        self.popoverFactory = popoverFactory
        super.init()
        contentViewController.onPreferredContentSizeChange = { [weak self] size in
            self?.popover?.contentSize = size
        }
    }

    func showContent() {
        guard !isClosing else {
            reopenAfterClose = true
            return
        }
        guard popover?.isShown != true else {
            return
        }
        presentNewPopover()
    }

    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else {
            return
        }
        isClosing = true
    }

    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else {
            return
        }
        isClosing = false
        guard reopenAfterClose else {
            return
        }
        reopenAfterClose = false
        DispatchQueue.main.async { [weak self] in
            self?.showContent()
        }
    }

    private func presentNewPopover() {
        guard let positioningView = positioningViewProvider() else {
            return
        }
        contentViewController.prepareForPopover()
        let newPopover = popoverFactory()
        newPopover.behavior = .transient
        newPopover.contentViewController = contentViewController
        newPopover.contentSize = contentViewController.preferredContentSize
        newPopover.delegate = self
        popover?.delegate = nil
        popover = newPopover
        newPopover.show(relativeTo: positioningView.bounds, of: positioningView, preferredEdge: .minY)
    }
}
