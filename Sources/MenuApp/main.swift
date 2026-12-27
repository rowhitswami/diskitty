import AppKit

if CommandLine.arguments.contains("--scan") {
    await printScan()
    exit(0)
}
// The bare program from a build would run beside the installed app, with the same versions and backups.
guard Bundle.main.bundleIdentifier != nil else {
    print("Build the app with scripts/build.sh and open that. --scan prints what it would show.")
    exit(1)
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
