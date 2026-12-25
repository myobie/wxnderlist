import Foundation
import SkipKit
import SwiftUI
import WxCore

/// Settings ▸ Import, as on the iPhone: where it's from, then the file(s). The server reads them;
/// the lists arrive with the sync that follows.
struct ImportScreen: View {
    let session: Session
    @State var sourceID = "todoist"
    @State var choosing = false
    @State var importing = false
    @State var picked: [URL] = []
    @State var names: [String] = []
    @State var types: [String] = []
    /// What the last import brought in, or why it didn't work.
    @State var result: String?
    /// Microsoft To Do's page on the web, when the server offers it.
    @State var microsoft: URL?
    @Environment(\.openURL) var openURL

    var source: ImportSource { ImportSource.all.first { $0.id == sourceID } ?? ImportSource.all[0] }

    var body: some View {
        Form {
            Section {
                Picker("From", selection: $sourceID) {
                    ForEach(ImportSource.all) { s in Text(s.title).tag(s.id) }
                }
                if importing {
                    Text(sourceID == "wxnderlist" ? "Restoring the backup…" : "Importing…").foregroundStyle(.secondary)
                } else {
                    Button(source.multiple ? "Choose Files…" : "Choose File…") { result = nil; choosing = true }
                }
                if let result { Text(result) }
                if let microsoft { Button(MicrosoftImport.button) { openURL(microsoft) } }
            } footer: {
                Text(ImportSource.explanation)
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Import")
        .task { microsoft = await session.engine.microsoftImport(server: session.account.server) }
        .withDocumentPicker(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: source.multiple,
                            selectedDocumentURLs: $picked, selectedFilenames: $names, selectedFileMimeTypes: $types)
        .onChange(of: picked) { _, urls in
            guard !urls.isEmpty else { return }
            let named = Self.named(urls, names)
            picked = []
            Task { await run(source, named) }
        }
    }

    /// The picker's copies carry Android's own file names; the importers read the extension,
    /// so each is copied to the name it had.
    static func named(_ urls: [URL], _ names: [String]) -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return urls.enumerated().map { i, url in
            let name = i < names.count && !names[i].isEmpty ? names[i] : url.lastPathComponent
            let copy = folder.appendingPathComponent(name)
            do { try FileManager.default.moveItem(at: url, to: copy); return copy } catch { return url }
        }
    }

    func run(_ source: ImportSource, _ urls: [URL]) async {
        guard let server = URL(string: session.account.server) else { return }
        importing = true
        defer {
            importing = false
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
        do {
            result = try await session.engine.importFiles(source, urls, server: server, token: session.account.token).summary
        } catch {
            result = "That import didn't work: \(UserFacingError.words(for: error))"
        }
    }
}

/// Download Backup: everything you can see, files included, as a .wxbackup file saved where
/// you choose (Android's Save to…). Restore it on any server with Import.
struct BackupRow: View {
    let session: Session
    @State var file: URL?
    @State var saving = false
    @State var downloading = false
    @State var said: String?

    var body: some View {
        Group {
            Button(downloading ? "Downloading…" : "Download Backup") { Task { await download() } }
                .disabled(downloading)
            if let said { Text(said).font(.footnote) }
        }
        .withDocumentExporter(isPresented: $saving, contentType: .data, documentURL: file) { outcome in
            switch outcome {
            case .success: said = "Saved the backup."
            case .failure(let error): said = "Couldn't save the backup: \(UserFacingError.words(for: error))"
            }
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            file = nil
        }
    }

    func download() async {
        guard let server = URL(string: session.account.server) else { return }
        downloading = true
        said = nil
        defer { downloading = false }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent(Backup.fileName())
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let saved = try await Backup.download(server: server, token: session.account.token, to: url)
            said = saved.warning
            file = url
            saving = true
        } catch {
            try? FileManager.default.removeItem(at: folder)
            said = "Couldn't download a backup: \(UserFacingError.words(for: error))"
        }
    }
}

/// Send Diagnostic Report (docs/diagnostics.md): the report first, as plain text, with Send;
/// then the code it got, or why it couldn't go with the report there to copy. What it says is
/// WxCore's `DiagnosticReport`, as on every client.
struct DiagnosticScreen: View {
    let session: Session
    @State var text: String?
    @State var sending = false
    @State var code: String?
    @State var support: String?
    @State var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let code {
                    Text(DiagnosticReport.sent(code: code, support: support)).font(.headline)
                } else if let problem {
                    Text(problem).foregroundStyle(Color(css: session.colors.fgDanger))
                    Text(DiagnosticReport.copyInstead(support: support)).font(.footnote).foregroundStyle(.secondary)
                    Button(DiagnosticReport.copyButton) { UIPasteboard.general.string = text }
                } else {
                    Text(DiagnosticReport.intro).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(text ?? "Making the report…")
                    .font(.caption).monospaced()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(css: session.colors.bgRaised)))
            }
            .padding()
        }
        .settingsPage(session)
        .navigationTitle(DiagnosticReport.title)
        .toolbar {
            if code == nil {
                Button(DiagnosticReport.sendButton) { Task { await send() } }
                    .disabled(sending || text == nil)
            }
        }
        .task {
            if text == nil { text = await session.diagnosticReport() }
        }
    }

    func send() async {
        guard let text, !sending else { return }
        sending = true
        defer { sending = false }
        do {
            let receipt = try await session.engine.sendDiagnosticReport(text)
            code = receipt.code
            support = receipt.support
            problem = nil
        } catch {
            DiagnosticLog.shared.record("diagnostic", error: error)
            support = DiagnosticReport.support(in: error)
            problem = UserFacingError.words(for: error)
        }
    }
}
