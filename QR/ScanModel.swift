import AppKit
import Vision

enum ScanOutcome {
    case found([String], NSScreen?)
    case empty(NSPoint)
    case cancel, close, failure(String)
}

enum QRDecoder {
    static func decode(_ image: CGImage) async throws -> [String] {
        var request = DetectBarcodesRequest()
        request.symbologies = [.qr]
        let observations = try await request.perform(on: image)
        return observations.sorted {
            let a = $0.boundingBox.cgRect
            let b = $1.boundingBox.cgRect
            return a.maxY == b.maxY ? a.minX < b.minX : a.maxY > b.maxY
        }.map { $0.payloadString ?? "" }
    }
}

struct Scan: Identifiable {
    let text: String
    let time: Date
    // Swift String equality would collapse canonically equivalent payloads.
    var id: Data { Data(text.utf8) }
    var unsupported: Bool { text.isEmpty }
    var title: String { unsupported ? "Unsupported content" : url == nil ? "Text" : "URL" }
    var icon: String { unsupported ? "questionmark.square" : url == nil ? "text.alignleft" : "link" }
    var preview: String {
        unsupported ? title : text.components(separatedBy: .newlines).joined(separator: " ")
    }

    var url: URL? {
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: text, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              url.port.map({ (0...65535).contains($0) }) ?? true else { return nil }
        return url
    }
}

struct History {
    private(set) var entries: [Scan] = []

    mutating func record(_ payloads: [String], at time: Date = .now) -> [Scan] {
        var seen = Set<Data>()
        let results = payloads.map { Scan(text: $0, time: time) }.filter { seen.insert($0.id).inserted }
        let previous = entries.filter { !seen.contains($0.id) }
        entries = Array((results.filter { !$0.unsupported } + previous).prefix(50))
        return results
    }

    mutating func remove(_ scan: Scan) {
        entries.removeAll { $0.id == scan.id }
    }
}
