import CoreImage
import Foundation
import Testing
@testable import QR

@Test func onlyWholeWebURLs() {
    for text in ["HTTPS://example.org/a?b=2", "http://localhost:8080", "https://example.org/a%20b"] {
        #expect(Scan(text: text, time: .now).url != nil)
    }
    for text in ["", "example.com", "https:///path", "https://", "tel:123", "file:///tmp/a",
                 "see http://example.org", "https://a b", "https://a\n", "https://a/%zz",
                 "https://a:99999", "javascript:alert(1)", "https://a\u{0}b"] {
        #expect(Scan(text: text, time: .now).url == nil)
    }
}

@Test func batchPreservesBytesAndExcludesUnsupportedFromHistory() {
    var history = History()
    let originals = ["é", "e\u{301}", "  Hello\n", "hello"]
    let results = history.record(originals + ["", "hello"])
    #expect(results.count == 5)
    #expect(history.entries.map(\.id) == originals.map { Data($0.utf8) })
    let later = Date(timeIntervalSince1970: 1234)
    _ = history.record(["hello", "new"], at: later)
    #expect(history.entries.prefix(2).map(\.text) == ["hello", "new"])
    #expect(history.entries.first?.time == later)
    history.remove(history.entries[2])
    #expect(history.entries.count == 4)
}

@Test func historyLimitDoesNotTruncateCurrentScan() {
    var history = History()
    let batch = history.record((0...50).map { String($0) })
    #expect(batch.count == 51)
    #expect(history.entries.count == 50)
    _ = history.record(["next"])
    #expect(history.entries.last?.text == "48")
}

@Test func decodeGeneratedQR() async throws {
    let qr = try #require(CIFilter(name: "CIQRCodeGenerator"))
    qr.setValue(Data("QR test".utf8), forKey: "inputMessage")
    let image = try #require(qr.outputImage).transformed(by: .init(scaleX: 10, y: 10))
    let padded = image.composited(over: CIImage(color: .white))
    let cg = try #require(CIContext().createCGImage(padded, from: image.extent.insetBy(dx: -40, dy: -40)))
    let decoded = try await QRDecoder.decode(cg)
    #expect(decoded == ["QR test"])
}

@Test func mixedScaleSelection() {
    let display = CGRect(x: -1200, y: 200, width: 1200, height: 800)
    let pixels = CGSize(width: 2400, height: 1600)
    let rect = CGRect(x: -1100.25, y: 300, width: 120, height: 50)
    #expect(ScreenScanner.pixelRect(rect, display: display, pixels: pixels) ==
        CGRect(x: 199, y: 1300, width: 241, height: 100))
    let edge = CGRect(x: -10, y: 990, width: 50, height: 50)
    #expect(ScreenScanner.pixelRect(edge, display: display, pixels: pixels) ==
        CGRect(x: 2380, y: 0, width: 20, height: 20))
}
