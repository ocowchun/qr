import AppKit
import XCTest
@testable import QR

final class WindowTests: XCTestCase {
    @MainActor
    func testRunningApplicationUsesPorcelainIcon() async throws {
        let icon = try XCTUnwrap(NSApp.applicationIconImage)
        var bounds = NSRect(x: 0, y: 0, width: 512, height: 512)
        let image = try XCTUnwrap(icon.cgImage(forProposedRect: &bounds, context: nil, hints: nil))
        let values = try await QRDecoder.decode(image)
        XCTAssertEqual(values, ["You scanned the scanner."])
    }

    @MainActor
    func testPreviewAndClosePreserveSession() async throws {
        let app = try XCTUnwrap(NSApp.delegate as? QR.App)
        let payload = "https://example.org/"
        let clipboardVersion = NSPasteboard.general.changeCount
        let result = try XCTUnwrap(app.history.record([payload]).first)
        app.show(.intro)
        let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == "QR" })
        defer { window.close(); app.history = History() }
        app.home()
        app.show(.detail(result))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(NSPasteboard.general.changeCount, clipboardVersion)
        XCTAssertNil(app.last)
        window.performClose(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(app.history.entries.map(\.text), [payload])
        app.home()
        XCTAssertTrue(window.isVisible)
        app.show(.empty)
        XCTAssertEqual(window.contentView?.frame.width, 310)
        app.back()
        XCTAssertEqual(window.contentView?.frame.width, 470)
    }
}
