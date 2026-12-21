import AppKit
import AVFoundation
import CoreImage

@MainActor
final class CameraScanner: NSObject, NSWindowDelegate {
    private let queue = DispatchQueue(label: "QR.camera")
    private var feed: CameraFeed?
    private var window: NSWindow?
    private let picker = NSPopUpButton()
    private let hint = NSTextField(labelWithString: "")
    private let preview = NSView()
    private var cameras: [AVCaptureDevice] = []
    private var completion: ((ScanOutcome) -> Void)?
    private var hintTask: Task<Void, Never>?

    func start(completion: @escaping (ScanOutcome) -> Void) {
        stop()
        self.completion = completion
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            center.addObserver(self, selector: #selector(devicesChanged), name: name, object: nil)
        }
        refreshDevices()
        guard let first = cameras.first else {
            finish(.failure("No camera is available. Connect a camera or scan the screen."))
            return
        }
        let preferred = AVCaptureDevice.systemPreferredCamera
        let device = cameras.first { $0.uniqueID == preferred?.uniqueID } ?? first
        showPreview()
        select(device)
    }

    func stop() {
        completion = nil
        NotificationCenter.default.removeObserver(self)
        stopFeed()
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        cameras = []
    }

    private func stopFeed() {
        hintTask?.cancel()
        hintTask = nil
        feed?.stop()
        feed = nil
        preview.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    private func finish(_ outcome: ScanOutcome) {
        let callback = completion
        stop()
        callback?(outcome)
    }

    private func refreshDevices() {
        cameras = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.filter { $0.isConnected }
        picker.removeAllItems()
        for camera in cameras {
            picker.menu?.addItem(withTitle: camera.localizedName, action: nil, keyEquivalent: "")
        }
        picker.isHidden = cameras.count <= 1
    }

    @objc private nonisolated func devicesChanged(_ notification: Notification) {
        Task { @MainActor in
            guard let previous = feed?.device else { return }
            refreshDevices()
            if let index = cameras.firstIndex(where: { $0.uniqueID == previous.uniqueID }) {
                picker.selectItem(at: index)
            } else {
                disconnected()
            }
        }
    }

    private func disconnected() {
        stopFeed()
        refreshDevices()
        guard let next = cameras.first else {
            finish(.failure("The camera disconnected. Reconnect it or scan the screen."))
            return
        }
        let alert = NSAlert()
        alert.messageText = "Camera disconnected"
        alert.addButton(withTitle: "Use \(next.localizedName)")
        alert.addButton(withTitle: "Home")
        let response = alert.runModal()
        guard completion != nil else { return }
        if response == .alertFirstButtonReturn { select(next) } else { finish(.cancel) }
    }

    @objc private func changeCamera() {
        guard cameras.indices.contains(picker.indexOfSelectedItem) else { return }
        select(cameras[picker.indexOfSelectedItem])
    }

    private func select(_ device: AVCaptureDevice) {
        stopFeed()
        picker.selectItem(at: cameras.firstIndex(where: { $0.uniqueID == device.uniqueID }) ?? 0)
        hint.stringValue = "Starting camera…"
        let camera = CameraFeed(device: device, queue: queue)
        feed = camera
        let video = AVCaptureVideoPreviewLayer(session: camera.session)
        video.frame = preview.bounds
        video.videoGravity = .resizeAspect
        preview.layer?.addSublayer(video)
        let side = preview.bounds.height * 0.68
        let guide = CALayer()
        guide.frame = CGRect(x: preview.bounds.midX - side/2, y: preview.bounds.midY - side/2,
                             width: side, height: side)
        guide.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        guide.borderWidth = 2
        guide.cornerRadius = 14
        preview.layer?.addSublayer(guide)

        camera.onEvent = { [weak self, weak camera] event in
            guard let self, let camera, self.feed === camera else { return }
            switch event {
            case .started:
                self.hint.stringValue = "Point the camera at a QR code"
                self.hintTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    self?.hint.stringValue = "Move closer or improve lighting"
                }
            case .found(let texts):
                self.finish(.found(texts, self.window?.screen))
            case .failed(let message):
                if !device.isConnected { self.disconnected() }
                else { self.finish(.failure(message)) }
            }
        }
        camera.start()
    }

    private func showPreview() {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window = panel
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.title = "Scan Camera"
        preview.frame = NSRect(x: 0, y: 60, width: 640, height: 360)
        preview.wantsLayer = true
        preview.layer?.backgroundColor = NSColor.black.cgColor
        panel.contentView?.addSubview(preview)
        picker.target = self
        picker.action = #selector(changeCamera)
        picker.setAccessibilityLabel("Camera")
        picker.frame = NSRect(x: 14, y: 16, width: 245, height: 28)
        panel.contentView?.addSubview(picker)
        hint.frame = NSRect(x: 266, y: 20, width: 270, height: 20)
        panel.contentView?.addSubview(hint)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelCamera))
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 535, y: 13, width: 94, height: 32)
        panel.contentView?.addSubview(cancel)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func cancelCamera() { finish(.cancel) }
    func windowWillClose(_ notification: Notification) { finish(.close) }
}

// All session mutations and frame admission run on the same serial queue across device switches.
private final class CameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Event {
        case started
        case found([String])
        case failed(String)
    }

    let device: AVCaptureDevice
    let session = AVCaptureSession()
    @MainActor var onEvent: (@MainActor (Event) -> Void)?
    private let queue: DispatchQueue
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var decoding: Task<Void, Never>?
    private var ended = false

    init(device: AVCaptureDevice, queue: DispatchQueue) {
        self.device = device
        self.queue = queue
    }

    func start() {
        queue.async { [self] in
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                end(.failed("Could not access the camera. Check camera access or close other camera apps."))
                return
            }
            session.addInput(input)
            guard session.canAddOutput(output) else {
                end(.failed("This camera cannot provide video frames. Try another camera."))
                return
            }
            session.addOutput(output)
            for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: name, object: session)
            }
            session.startRunning()
            guard session.isRunning else {
                end(.failed("The camera could not start. Close other camera apps and try again."))
                return
            }
            Task { @MainActor in self.onEvent?(.started) }
        }
    }

    @objc private func interrupted(_ notification: Notification) {
        queue.async { self.end(.failed("Camera capture stopped. Check the connection and try again.")) }
    }

    func stop() {
        queue.async { self.end(nil) }
    }

    private func end(_ event: Event?) {
        guard !ended else { return }
        ended = true
        NotificationCenter.default.removeObserver(self)
        decoding?.cancel()
        decoding = nil
        session.stopRunning()
        if let event { Task { @MainActor in self.onEvent?(event) } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard !ended, decoding == nil, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let frame = CIImage(cvPixelBuffer: buffer)
        guard let image = context.createCGImage(frame, from: frame.extent) else {
            end(.failed("Could not prepare the camera image. Try another camera."))
            return
        }
        decoding = Task {
            do {
                let texts = try await QRDecoder.decode(image)
                queue.async {
                    self.decoding = nil
                    if !texts.isEmpty { self.end(.found(texts)) }
                }
            } catch {
                queue.async { self.end(.failed("Could not scan the camera image. Try scanning again.")) }
            }
        }
    }
}
