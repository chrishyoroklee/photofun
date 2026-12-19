import AppKit

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate

if CommandLine.arguments.contains("--selftest") {
    var screenshots: URL?
    if let i = CommandLine.arguments.firstIndex(of: "--screenshots"), i + 1 < CommandLine.arguments.count {
        screenshots = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    }
    exit(SelfTest.run(appDelegate: appDelegate, screenshotDirectory: screenshots))
}

app.setActivationPolicy(.regular)
app.run()
