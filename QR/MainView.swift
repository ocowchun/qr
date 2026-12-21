import SwiftUI

struct MainView: View {
    @ObservedObject var app: App
    @AppStorage("scanOnLaunch") private var autoScan = true

    var body: some View {
        VStack(spacing: 16) {
            switch app.page {
            case .intro:
                message("viewfinder", "Scan your screen",
                        "QR temporarily freezes all displays so you can select a code. Images stay on this Mac and are never saved or uploaded.")
                Button("Enable Screen Access") { app.finishIntro(enable: true) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Skip for Now") { app.finishIntro(enable: false) }.buttonStyle(.link)
            case .home:
                home
            case .denied(let mode):
                message("lock", mode == .screen ? "Screen Recording access needed" : "Camera access needed",
                        "Allow QR in System Settings → Privacy & Security. If access doesn’t take effect, quit QR and reopen it.")
                HStack {
                    Button("Home") { app.home() }
                    Button("Open System Settings") { app.settings(mode) }.buttonStyle(.borderedProminent)
                }
            case .failure(let mode, let reason):
                message("exclamationmark.triangle", "Scan interrupted", reason)
                HStack {
                    Button("Home") { app.home() }
                    if mode == .camera { Button("Scan Screen") { app.scan(.screen) } }
                    Button("Try Again") { app.scan(mode) }.keyboardShortcut(.defaultAction)
                }
            case .empty:
                Text("No QR code found").font(.headline)
                HStack {
                    Button("Cancel") { app.home() }
                    Button("Try Again") { app.scan(.screen) }.keyboardShortcut(.defaultAction)
                }
            case .list:
                Text("\(app.batch.count) results").font(.title2.bold())
                rows(app.batch, recent: false)
                footer
            case .detail(let item):
                detail(item)
                footer
            }
            if !app.feedback.isEmpty {
                Text(app.feedback).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func message(_ symbol: String, _ title: String, _ description: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 38)).foregroundStyle(.tint)
            Text(title).font(.title2.bold())
            Text(description).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var home: some View {
        Group {
            HStack(spacing: 12) {
                action("Scan Screen", "viewfinder", "⌘1", .screen)
                action("Scan Camera", "camera", "⌘2", .camera)
            }
            HStack {
                Text("Recent Scans").font(.headline)
                Spacer()
                if !app.history.entries.isEmpty {
                    Button("Clear All") { app.history = History() }.buttonStyle(.link)
                }
            }
            if app.history.entries.isEmpty {
                VStack(spacing: 6) {
                    Text("No scans yet").font(.headline)
                    Text("Recent scans stay here until you quit QR.").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rows(app.history.entries, recent: true)
            }
            Divider()
            Toggle("Start screen scanning on launch", isOn: $autoScan)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func action(_ title: String, _ icon: String, _ shortcut: String, _ mode: Mode) -> some View {
        Button { app.scan(mode) } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title).foregroundStyle(.tint)
                Text(title).font(.headline)
                Text(shortcut).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
        }.controlSize(.large)
    }

    private func rows(_ items: [Scan], recent: Bool) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        Button {
                            app.show(.detail(item))
                        } label: {
                            HStack {
                                Image(systemName: item.icon).foregroundStyle(.tint).frame(width: 20)
                                Text(verbatim: item.preview).lineLimit(1)
                                Spacer(minLength: 0)
                                if recent {
                                    Text(item.time, style: .time).foregroundStyle(.secondary).fixedSize()
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if recent {
                            Button { app.history.remove(item) } label: {
                                Image(systemName: "xmark.circle")
                            }.buttonStyle(.borderless).accessibilityLabel("Delete scan")
                        } else if !item.unsupported {
                            Button("Copy") { app.copy(item) }
                        }
                    }.frame(minHeight: 36)
                    Divider()
                }
            }.padding(.horizontal, 5)
        }
    }

    private func detail(_ item: Scan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(item.title, systemImage: item.icon).font(.title2.bold())
            if item.unsupported {
                Text("This QR code has no readable text.")
                Spacer()
            } else {
                PayloadView(text: item.text).id(item.id)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button("Copy") { app.copy(item) }
                    Spacer()
                    if item.url != nil {
                        Button("Open in Browser") { app.openURL(item) }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            if case .detail = app.page, app.batch.count > 1 {
                Button("Back") { app.back() }
            }
            Button("Home") { app.home() }
            Spacer()
            Button("Scan Again") { if let mode = app.last { app.scan(mode) } }
                .buttonStyle(.borderedProminent)
        }
    }
}

// Use a plain text view so the responder chain can distinguish selected text from a full copy.
private struct PayloadView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.isAutomaticLinkDetectionEnabled = false
            view.isAutomaticDataDetectionEnabled = false
            view.isContinuousSpellCheckingEnabled = false
            view.textContainerInset = NSSize(width: 10, height: 12)
            view.font = .systemFont(ofSize: 15)
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}
