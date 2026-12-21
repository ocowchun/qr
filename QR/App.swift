import SwiftUI
import AVFoundation

enum Mode { case screen, camera }

enum Page {
    case intro, home, denied(Mode), failure(Mode, String), empty, list, detail(Scan)
}

@main
@MainActor
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    static func main() {
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    @Published var page = Page.home
    @Published var history = History()
    @Published var feedback = ""
    private(set) var batch: [Scan] = []
    private(set) var last: Mode?
    private let screen = ScreenScanner()
    private let camera = CameraScanner()
    private var session: UUID?
    private var monitor: Any?
    private let defaults = UserDefaults.standard
    private lazy var window: NSWindow = {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "QR"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: MainView(app: self))
        host.sizingOptions = []
        window.contentView = host
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Load the Dock tile directly even when macOS has cached an older bundle icon.
        if let file = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           let url = Bundle.main.url(forResource: file, withExtension: nil),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        defaults.register(defaults: ["scanOnLaunch": true])
        installMenu()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleeping),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSApp.activate()
        launch()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if session != nil { return true }
        if window.isVisible || window.isMiniaturized {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            launch()
        }
        return false
    }

    private func launch() {
        if !defaults.bool(forKey: "introduced") {
            show(.intro)
        } else if defaults.bool(forKey: "scanOnLaunch") && CGPreflightScreenCaptureAccess() {
            scan(.screen)
        } else {
            home()
        }
    }

    func finishIntro(enable: Bool) {
        defaults.set(true, forKey: "introduced")
        guard enable else { home(); return }
        if CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() {
            scan(.screen)
        } else {
            show(.denied(.screen))
        }
    }

    func scan(_ mode: Mode) {
        guard session == nil else { return }
        if mode == .screen && !CGPreflightScreenCaptureAccess() {
            show(.intro)
            return
        }
        let token = UUID()
        session = token
        last = mode
        batch = []
        window.orderOut(nil)
        page = .home
        let completion: (ScanOutcome) -> Void = { [weak self] outcome in
            guard let self, self.session == token else { return }
            self.stop()
            switch outcome {
            case .cancel: self.home()
            case .close: self.close()
            case .failure(let message):
                if mode == .screen && !CGPreflightScreenCaptureAccess() ||
                    mode == .camera && AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
                    self.show(.denied(mode))
                } else {
                    self.show(.failure(mode, message))
                }
            case .empty(let point):
                self.show(.empty, on: NSScreen.screens.first { $0.frame.contains(point) }, near: point)
            case .found(let strings, let display):
                self.batch = self.history.record(strings)
                guard let first = self.batch.first else { self.home(); return }
                self.show(self.batch.count == 1 ? .detail(first) : .list, on: display)
            }
        }
        if mode == .screen {
            screen.start(completion: completion)
        } else {
            Task {
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                guard session == token else { return }
                if allowed { camera.start(completion: completion) }
                else { stop(); show(.denied(.camera)) }
            }
        }
    }

    private func stop() {
        session = nil
        screen.stop()
        camera.stop()
    }

    @objc private func sleeping() {
        if session != nil { home() }
    }

    func home() {
        stop()
        batch = []
        show(.home)
    }

    func back() {
        if case .detail = page, batch.count > 1 { show(.list) }
        else { home() }
    }

    func show(_ next: Page, on display: NSScreen? = nil, near point: NSPoint? = nil) {
        feedback = ""
        page = next
        let size: CGSize
        switch next {
        case .empty: size = CGSize(width: 310, height: 160)
        case .intro, .denied, .failure: size = CGSize(width: 420, height: 300)
        default: size = CGSize(width: 470, height: 404)
        }
        let target = display ?? (window.isVisible ? window.screen : NSScreen.main)
        window.setContentSize(size)
        if let bounds = target?.visibleFrame {
            let center = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let frame = window.frame
            window.setFrameOrigin(NSPoint(
                x: max(bounds.minX, min(center.x - frame.width / 2, bounds.maxX - frame.width)),
                y: max(bounds.minY, min(center.y - frame.height / 2, bounds.maxY - frame.height))))
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        switch next {
        case .detail(let scan): announce(scan.title + " result")
        case .list: announce("\(batch.count) results")
        case .failure(_, let reason): announce(reason)
        case .denied: announce("Access required")
        case .empty: announce("No QR code found")
        default: break
        }
    }

    private func announce(_ message: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func copy(_ item: Scan) {
        guard !item.unsupported else { return }
        NSPasteboard.general.clearContents()
        feedback = NSPasteboard.general.setString(item.text, forType: .string) ? "Copied" : "Copy failed. Try again."
        announce(feedback)
    }

    func openURL(_ item: Scan) {
        guard let url = item.url else { return }
        if !NSWorkspace.shared.open(url) {
            feedback = "Couldn’t open the browser. Copy the URL instead."
            announce(feedback)
        }
    }

    func settings(_ mode: Mode) {
        let pane = mode == .screen ? "ScreenCapture" : "Camera"
        if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane)!) {
            feedback = "Open Privacy & Security in System Settings."
        }
    }

    func windowWillClose(_ notification: Notification) { close() }

    @objc private func close() {
        stop()
        batch = []
        feedback = ""
        page = .home
        window.orderOut(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        close()
        history = History()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func installMenu() {
        let bar = NSMenu()
        let app = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = app
        bar.addItem(appItem)
        app.addItem(withTitle: "Hide QR", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit QR", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenu(title: "File")
        let fileItem = NSMenuItem()
        fileItem.submenu = file
        bar.addItem(fileItem)
        file.addItem(withTitle: "Close", action: #selector(close), keyEquivalent: "w").target = self
        NSApp.mainMenu = bar
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if NSApp.modalWindow != nil { return false }
        if event.keyCode == 53 && flags.isEmpty {
            if session != nil { home(); return true }
            guard window.isKeyWindow else { return false }
            if case .intro = page { finishIntro(enable: false) } else { back() }
            return true
        }
        guard flags == .command, session == nil, window.isKeyWindow else { return false }
        switch page {
        case .detail, .home, .list: break
        default: return false
        }
        switch event.charactersIgnoringModifiers {
        case "1": scan(.screen)
        case "2": scan(.camera)
        case "r": if let last { scan(last) }
        case "o": if case .detail(let item) = page { openURL(item) }
        case "a":
            guard let text = window.firstResponder as? NSTextView else { return false }
            text.selectAll(nil)
        case "c":
            if let text = window.firstResponder as? NSTextView, text.selectedRange().length > 0 {
                text.copy(nil)
            } else if case .detail(let item) = page { copy(item) }
        default: return false
        }
        return true
    }
}
