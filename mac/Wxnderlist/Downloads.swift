import AppKit
import WxCore

/// Download, in a file's menus: puts a copy in the Downloads folder.
@MainActor enum Downloads {
    /// Copies `file` into `folder` under its own name, or "name 2.png" if that's taken (nothing is
    /// ever replaced). The copy keeps macOS's "downloaded from the internet" mark.
    static func copy(_ file: URL, into folder: URL) throws -> URL {
        let name = file.deletingPathExtension().lastPathComponent, type = file.pathExtension
        var number = 1
        while true {
            let numbered = number == 1 ? name : "\(name) \(number)"
            let copy = folder.appendingPathComponent(type.isEmpty ? numbered : "\(numbered).\(type)")
            do {
                try FileManager.default.copyItem(at: file, to: copy)
                return copy
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }

    /// Fetches the files (kept ones aren't fetched again), copies them to Downloads and says so in the toast.
    static func save(_ files: [FileRecord], model: AppModel) {
        let engine = model.engine
        Task { @MainActor in
            do {
                // The app checks use a folder of their own.
                let test = Checks.running ? ProcessInfo.processInfo.environment["WX_DOWNLOADS"] : nil
                let folder = try test.map { URL(fileURLWithPath: $0) } ?? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                var saved: [URL] = []
                for file in files { saved.append(try copy(try await FileCache.shared.file(file, engine: engine), into: folder)) }
                guard let first = saved.first else { return }
                model.say(.done(String(localized: "Saved to Downloads"), message: saved.count == 1 ? String(localized: "Saved \(first.lastPathComponent) to Downloads") : String(localized: "Saved \(saved.count) files to Downloads")))
            } catch {
                model.say(.problem(String(localized: "Couldn't download it: \(error.localizedDescription)")))
            }
        }
    }
}
