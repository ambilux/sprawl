import AppKit

let app = NSApplication.shared
if Benchmark.isOn, ProcessInfo.processInfo.environment["SPRAWL_DATA_DIR"] == nil {
    // Measuring never touches the real boards.
    setenv("SPRAWL_DATA_DIR", Benchmark.folder! + "/data", 1)
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(Benchmark.isOn ? .accessory : .regular)
app.run()
