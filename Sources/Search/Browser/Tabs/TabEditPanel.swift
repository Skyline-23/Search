import Combine
import SwiftUI

/// Both the site card and suggestions leave the first responder in the
/// address field. The edge facing the field stays fixed when rows change.
final class TabEditPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private var resizing: AnyCancellable?

    func follow(_ host: TabPanelContent, above: Bool, trailing: Bool = false) {
        resizing = host.sizes.receive(on: DispatchQueue.main)
            .sink { [weak self] fitted in
                guard let self, fitted.width > 0, fitted.height > 0, self.frame.size != fitted else { return }
                var frame = self.frame
                if !above { frame.origin.y += frame.height - fitted.height }
                if trailing { frame.origin.x += frame.width - fitted.width }
                frame.size = fitted
                self.setFrame(frame, display: true)
            }
    }

    func dismiss() {
        resizing = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
        contentView = nil
    }
}

final class TabPanelContent: NSHostingView<AnyView> {
    fileprivate let sizes = PassthroughSubject<NSSize, Never>()

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        // SwiftUI can change the layout without invalidating intrinsic
        // size. Measure here and let the panel resize after layout.
        let fitted = fittingSize
        let size = NSSize(width: ceil(fitted.width), height: ceil(fitted.height))
        if size != frame.size { sizes.send(size) }
    }
}
