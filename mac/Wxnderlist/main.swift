import AppKit

// A release has nothing that keeps unit tests out of real data (Checks), so it doesn't run them: it quits before it opens anything.
#if !DEBUG
if ["XCTestConfigurationFilePath", "XCTestBundlePath"].contains(where: { ProcessInfo.processInfo.environment[$0] != nil }) {
    FileHandle.standardError.write(Data("Unit tests need a Debug build: a release would open your own data. Use make mac-test.\n".utf8))
    exit(1)
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
