import AppKit
import ScreenCaptureKit

@MainActor
final class ScreenScanner: NSObject {
    private var panels: [SelectionPanel] = []
    private var completion: ((ScanOutcome) -> Void)?
    private var task: Task<Void, Never>?

    func start(completion: @escaping (ScanOutcome) -> Void) {
        stop()
        self.completion = completion
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let screens = NSScreen.screens
        let pointer = NSEvent.mouseLocation
        task = Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let excluded = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                for screen in screens {
                    try Task.checkCancellation()
                    let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
                    guard let display = content.displays.first(where: { $0.displayID == id }) else {
                        displayChanged()
                        return
                    }
                    let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
                    let config = SCStreamConfiguration()
                    config.width = Int(screen.frame.width * CGFloat(filter.pointPixelScale))
                    config.height = Int(screen.frame.height * CGFloat(filter.pointPixelScale))
                    config.showsCursor = false
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    try Task.checkCancellation()
                    let panel = SelectionPanel(display: screen, image: image, scanner: self)
                    panels.append(panel)
                }
                guard let active = panels.first(where: { $0.frame.contains(pointer) }) ?? panels.first else {
                    displayChanged()
                    return
                }
                for panel in panels { panel.orderFrontRegardless() }
                active.canvas.showTools()
                active.makeKey()
                active.makeFirstResponder(active.canvas)
            } catch {
                if !Task.isCancelled {
                    finish(.failure("Could not capture the screen. Check Screen Recording access and try again."))
                }
            }
        }
    }

    @objc private func displayChanged() {
        finish(.failure("The display setup changed. Start a new selection."))
    }

    private func removePanels() {
        NotificationCenter.default.removeObserver(self)
        panels.forEach { $0.orderOut(nil); $0.canvas.image = nil }
        panels.removeAll()
    }

    func stop() {
        task?.cancel()
        task = nil
        completion = nil
        removePanels()
    }

    fileprivate func finish(_ outcome: ScanOutcome) {
        let callback = completion
        stop()
        callback?(outcome)
    }

    fileprivate func dragging(_ active: Bool) {
        for panel in panels { panel.canvas.tools?.isHidden = active }
    }

    fileprivate func nextDisplay(after canvas: SelectionView) {
        guard let index = panels.firstIndex(where: { $0.canvas === canvas }) else { return }
        let next = panels[(index + 1) % panels.count]
        next.makeKey()
        next.makeFirstResponder(next.canvas)
        next.canvas.showKeyboardCursor()
    }

    nonisolated static func pixelRect(_ selection: CGRect, display: CGRect, pixels: CGSize) -> CGRect {
        let xScale = pixels.width / display.width
        let yScale = pixels.height / display.height
        return CGRect(x: (selection.minX - display.minX) * xScale,
                      y: (display.maxY - selection.maxY) * yScale,
                      width: selection.width * xScale, height: selection.height * yScale)
            .integral.intersection(CGRect(origin: .zero, size: pixels))
    }

    fileprivate func scan(_ rect: CGRect, on display: NSScreen, image: CGImage) {
        let pixels = CGSize(width: image.width, height: image.height)
        let region = Self.pixelRect(rect, display: display.frame, pixels: pixels)
        // A CGImage crop can retain its parent. Copy the pixels before releasing the snapshots.
        guard let crop = image.cropping(to: region),
              let context = CGContext(data: nil, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            finish(.failure("Could not crop this selection. Try a smaller area."))
            return
        }
        context.draw(crop, in: CGRect(origin: .zero, size: region.size))
        guard let input = context.makeImage() else {
            finish(.failure("Could not prepare this selection. Try a smaller area."))
            return
        }
        removePanels()
        task = Task {
            do {
                let texts = try await QRDecoder.decode(input)
                guard !Task.isCancelled else { return }
                let center = NSPoint(x: rect.midX, y: rect.midY)
                finish(texts.isEmpty ? .empty(center) : .found(texts, display))
            } catch {
                if !Task.isCancelled { finish(.failure("Could not read the selection. Try scanning again.")) }
            }
        }
    }
}

private final class SelectionPanel: NSPanel {
    let canvas: SelectionView
    override var canBecomeKey: Bool { true }

    init(display: NSScreen, image: CGImage, scanner: ScreenScanner) {
        canvas = SelectionView(frame: CGRect(origin: .zero, size: display.frame.size))
        super.init(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(display.frame, display: false)
        canvas.scanner = scanner
        canvas.image = image
        canvas.display = display
        contentView = canvas
        makeFirstResponder(canvas)
    }

    override func cancelOperation(_ sender: Any?) { canvas.cancel() }
    override func performClose(_ sender: Any?) { canvas.scanner?.finish(.close) }
}

private final class SelectionView: NSView {
    weak var scanner: ScreenScanner?
    var image: CGImage?
    var display: NSScreen?
    var tools: NSView?
    private var anchor: NSPoint?
    private var cursor: NSPoint?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    func showTools() {
        let label = NSTextField(labelWithString: "Drag to scan · Arrows to move · Return to set corners · Tab for display")
        let home = NSButton(title: "Home", target: self, action: #selector(cancel))
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        let stack = NSStackView(views: [label, home, cancelButton])
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        let panel = NSVisualEffectView()
        panel.blendingMode = .withinWindow
        panel.material = .popover
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 14
        panel.addSubview(stack)
        addSubview(panel)
        stack.frame.size = stack.fittingSize
        panel.frame = CGRect(x: bounds.midX - stack.frame.midX,
            y: bounds.maxY - stack.frame.height - 44, width: stack.frame.width, height: stack.frame.height)
        tools = panel
    }

    @objc func cancel() { scanner?.finish(.cancel) }

    private var selection: CGRect {
        guard let a = anchor, let b = cursor else { return .zero }
        return CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        context.draw(image, in: bounds)
        context.setFillColor(NSColor.black.withAlphaComponent(0.4).cgColor)
        context.addRect(bounds)
        context.addRect(selection)
        context.fillPath(using: .evenOdd)
        context.setStrokeColor(NSColor.white.cgColor)
        context.stroke(selection, width: 2)
        if let cursor {
            context.strokeEllipse(in: CGRect(x: cursor.x-5, y: cursor.y-5, width: 10, height: 10))
        }
    }

    private func clamped(_ p: NSPoint) -> NSPoint {
        NSPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        cursor = clamped(event.locationInWindow)
        anchor = cursor
        scanner?.dragging(true)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        cursor = clamped(event.locationInWindow)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        cursor = clamped(event.locationInWindow)
        commitSelection()
    }

    private func commitSelection() {
        guard !selection.isEmpty, let window, let display, let image else {
            anchor = nil
            scanner?.dragging(false)
            needsDisplay = true
            return
        }
        scanner?.scan(window.convertToScreen(selection), on: display, image: image)
    }

    func showKeyboardCursor() {
        if cursor == nil { cursor = NSPoint(x: bounds.midX, y: bounds.midY) }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var point = cursor ?? NSPoint(x: bounds.midX, y: bounds.midY)
        switch event.keyCode {
        case 53: cancel(); return
        case 48 where anchor == nil:
            cursor = nil
            needsDisplay = true
            scanner?.nextDisplay(after: self)
            return
        case 36, 76:
            if anchor != nil { commitSelection(); return }
            anchor = point
            scanner?.dragging(true)
        case 123: point.x -= step
        case 124: point.x += step
        case 125: point.y -= step
        case 126: point.y += step
        default: super.keyDown(with: event); return
        }
        cursor = clamped(point)
        needsDisplay = true
    }
}
