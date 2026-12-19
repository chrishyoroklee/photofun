import AppKit

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate

if CommandLine.arguments.contains("--selftest") {
    exit(SelfTest.run(appDelegate: appDelegate))
}

app.setActivationPolicy(.regular)
app.run()
