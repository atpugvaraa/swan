import Foundation

// `swift android setup`: get a machine to the point where `swift android build` works.
//
// Swift for Android needs four things to agree: a swift.org toolchain, the Swift SDK for Android
// built for exactly that toolchain, an NDK, and the SDK linked to that NDK. Getting two of them out
// of step gives errors like `unknown argument: '-target-arch-variant'` that say nothing about the
// cause. setup pins them together, reports what is wrong, and fixes what it can after asking.

struct Pins: Equatable {
    var swift: String
    var sdkURL: String
    var sdkChecksum: String?
    var ndk: String?
    /// The name `swift sdk list` shows for it.
    var sdkName: String { "swift-\(swift)-RELEASE_android" }
}

/// Versions that are known to work together. Checksums are from swift.org's getting-started page.
let knownPins: [String: Pins] = [
    "6.4.2": Pins(
        swift: "6.4.2",
        sdkURL: "https://download.swift.org/swift-6.4.2-release/android-sdk/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE_android.artifactbundle.tar.gz",
        sdkChecksum: "4d6ad63ea74becd58e123ff58b1b48c3be5ec0db0dff0ea5abe37ac007dd3233",
        ndk: "30.0.16248370"
    )
]

struct SetupOptions: Equatable {
    var check = false  // report only, change nothing, exit 1 when something is missing
    var yes = false  // do not ask
    var use = false  // make the pinned toolchain the active one
    var swift: String?

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--check": check = true
            case "--yes", "-y": yes = true
            case "--use": use = true
            case "--swift":
                guard let value = rest.popFirst() else { throw Failure(message: "--swift needs a version") }
                swift = value
            default: throw Failure(message: "unknown option \(argument)\n\n\(usage)")
            }
        }
    }
}

/// The pins to use: `--swift`, else `swan.json`'s "swift", else the newest known. `swan.json` may also
/// set "ndk", "sdkURL" and "sdkChecksum", which is how a version this tool does not know is used.
func resolvePins(swift requested: String?, config: [String: Any]) throws -> Pins {
    let newest = knownPins.keys.sorted { $0.compare($1, options: .numeric) == .orderedAscending }.last!
    let version = requested ?? config["swift"] as? String ?? newest
    var pins = knownPins[version] ?? Pins(
        swift: version,
        sdkURL: "https://download.swift.org/swift-\(version)-release/android-sdk/swift-\(version)-RELEASE/swift-\(version)-RELEASE_android.artifactbundle.tar.gz",
        sdkChecksum: nil,
        ndk: nil
    )
    if let ndk = config["ndk"] as? String { pins.ndk = ndk }
    if let url = config["sdkURL"] as? String { pins.sdkURL = url }
    if let checksum = config["sdkChecksum"] as? String { pins.sdkChecksum = checksum }
    guard pins.ndk != nil else {
        throw Failure(message: "no NDK is pinned for Swift \(version). Set \"ndk\" in swan.json (the Swift SDK's notes say which).")
    }
    return pins
}

/// `javac 27.0.1.0.3` → 27, `javac 1.8.0_402` → 8
func javaMajor(_ versionOutput: String) -> Int? {
    guard let match = versionOutput.firstMatch(of: /(\d+)(?:\.(\d+))?/) else { return nil }
    let first = Int(match.1)!
    return first == 1 ? match.2.flatMap { Int($0) } : first
}

/// Puts `bin` first, once, so a switched-to toolchain wins over the one this process started with.
func pathPrepending(_ bin: String, to path: String) -> String {
    ([bin] + path.split(separator: ":").map(String.init).filter { $0 != bin }).joined(separator: ":")
}

func loadConfig() -> [String: Any] {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: "swan.json")) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

func confirm(_ question: String, _ options: SetupOptions) -> Bool {
    if options.yes || ProcessInfo.processInfo.environment["CI"] != nil { return true }
    print("\(question) [y/N] ", terminator: "")
    fflush(nil)  // not stdout: Swift 6 rejects that global on Linux
    return readLine()?.lowercased().hasPrefix("y") == true
}

// MARK: - What is true now

func toolchainMatches(_ pins: Pins) -> Bool {
    (output([swift, "--version"]) ?? "").contains("swift-\(pins.swift)-RELEASE")
}

func sdkInstalled(_ pins: Pins) -> Bool {
    (output([swift, "sdk", "list"]) ?? "").split(separator: "\n").contains { $0 == pins.sdkName[...] }
}

func ndkPath(_ pins: Pins) -> String? {
    guard let home = try? androidHome(), let ndk = pins.ndk else { return nil }
    let path = "\(home)/ndk/\(ndk)"
    return FileManager.default.fileExists(atPath: path) ? path : nil
}

/// The folder the Swift SDK for Android sits in, once it is installed.
func sdkBundle(_ pins: Pins) -> String? {
    guard sdkInstalled(pins),
          let root = try? sdkPath("sdkRootPath", sdk: pins.sdkName, triple: "aarch64-unknown-linux-android28")
    else { return nil }
    return URL(fileURLWithPath: root).deletingLastPathComponent().path
}

/// The SDK's sysroot holds links to the NDK, which the SDK's own script makes.
func sdkLinked(_ pins: Pins) -> Bool {
    guard let bundle = sdkBundle(pins) else { return false }
    return FileManager.default.fileExists(atPath: "\(bundle)/ndk-sysroot/usr/lib/aarch64-linux-android")
}

func jdkMajor() -> Int? {
    let result = capture(["javac", "-version"])
    return result.succeeded ? javaMajor(result.text) : nil
}

func verbLinked() -> Bool {
    ["android", "jvm"].allSatisfy { (output([swift, $0]) ?? "").hasPrefix("USAGE: swift \($0)") }
}

// MARK: - Fixes

/// Always absolute: later steps need the directory it is in, and a bare name has none.
func swiftlyPath() -> String? {
    let home = NSHomeDirectory()
    if let found = output(["which", "swiftly"]), found.hasPrefix("/") { return found }
    return ["\(home)/.swiftly/bin/swiftly", "\(home)/.local/share/swiftly/bin/swiftly"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// swiftly's own installer, from swift.org. ponytail: written from swiftly's documentation, and only
/// ever run on a machine without swiftly; check it on a clean runner when it changes.
func bootstrapSwiftly() throws {
    let fm = FileManager.default
    let directory = NSTemporaryDirectory() + "swan-swiftly"
    try? fm.removeItem(atPath: directory)
    try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
    #if os(macOS)
    try run(["curl", "-fsSL", "-o", "\(directory)/swiftly.pkg", "https://download.swift.org/swiftly/darwin/swiftly.pkg"])
    try run(["installer", "-pkg", "\(directory)/swiftly.pkg", "-target", "CurrentUserHomeDirectory"], quiet: true)
    try run([NSHomeDirectory() + "/.swiftly/bin/swiftly", "init", "--quiet-shell-followup", "--assume-yes", "--skip-install"])
    #else
    try run(["sh", "-c", "cd '\(directory)' && curl -fsSL \"https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz\" | tar xz && ./swiftly init --assume-yes --skip-install --quiet-shell-followup"])
    #endif
}

/// Global, because a plain `swiftly use` writes a .swift-version file into the current directory,
/// which for a project would drop a file into its repository.
func swiftlyUseArguments(_ version: String) -> [String] { ["use", "--global-default", "--assume-yes", version] }

/// The directory a later CI step needs on PATH to find swiftly's toolchain, when it is not already there.
func swiftlyBinDirectory(_ swiftly: String?) -> String? {
    guard let swiftly, swiftly.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: swiftly).deletingLastPathComponent().path
}

func ensureToolchain(_ pins: Pins, _ options: SetupOptions) throws {
    if toolchainMatches(pins) { return }
    var swiftly = swiftlyPath()
    if swiftly == nil {
        guard confirm("swiftly is not installed. Install it from swift.org?", options) else { return }
        try bootstrapSwiftly()
        swiftly = swiftlyPath()
    }
    guard let swiftly else { throw Failure(message: "swiftly did not install; see https://www.swift.org/install") }
    if !(output([swiftly, "list"]) ?? "").contains(pins.swift) {
        guard confirm("Install Swift \(pins.swift) with swiftly?", options) else { return }
        try run([swiftly, "install", "--assume-yes", pins.swift])
    }
    if options.use {
        try run([swiftly] + swiftlyUseArguments(pins.swift))
        // This process keeps its old PATH, so later steps would still find the old `swift`.
        if let bin = swiftlyBinDirectory(swiftly) {
            setenv("PATH", pathPrepending(bin, to: ProcessInfo.processInfo.environment["PATH"] ?? ""), 1)
        }
    } else {
        print("Swift \(pins.swift) is installed but is not the active toolchain. Run `swiftly use \(pins.swift)`, then `swift android setup` again, or pass --use.")
    }
}

func isNonInteractive(_ options: SetupOptions) -> Bool {
    options.yes || ProcessInfo.processInfo.environment["CI"] != nil
}

/// Fetching the SDK archive does not depend on the toolchain, so start it while the toolchain installs.
/// Only worth it when the toolchain has to install, and only when nobody is about to be asked.
func shouldPredownloadSDK(check: Bool, nonInteractive: Bool, toolchainMatches: Bool, sdkInstalled: Bool, hasChecksum: Bool) -> Bool {
    !check && nonInteractive && !toolchainMatches && !sdkInstalled && hasChecksum
}

/// `swift sdk install` recognises an archive by its extension.
func sdkDownloadPath(_ pins: Pins) -> String {
    NSTemporaryDirectory() + "swan-sdk/\(pins.sdkName).artifactbundle.tar.gz"
}

struct SDKDownload {
    let process: Process
    let file: String
}

func startSDKDownload(_ pins: Pins, _ options: SetupOptions) -> SDKDownload? {
    guard shouldPredownloadSDK(check: options.check, nonInteractive: isNonInteractive(options), toolchainMatches: toolchainMatches(pins),
                               sdkInstalled: sdkInstalled(pins), hasChecksum: pins.sdkChecksum != nil)
    else { return nil }
    let file = sdkDownloadPath(pins)
    try? FileManager.default.createDirectory(atPath: URL(fileURLWithPath: file).deletingLastPathComponent().path, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["curl", "-fsSL", "-o", file, pins.sdkURL]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    return SDKDownload(process: process, file: file)
}

func sha256(of path: String) -> String? {
    output(["sh", "-c", "(sha256sum '\(path)' 2>/dev/null || shasum -a 256 '\(path)') | cut -d' ' -f1"])
}

/// Prints how long a step took, when it took long enough to matter.
func timed<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
    let start = Date()
    defer {
        let seconds = Int(Date().timeIntervalSince(start))
        if seconds >= 2 { print("  \(name): \(seconds)s") }
    }
    return try body()
}

func ensureSDK(_ pins: Pins, _ options: SetupOptions, download: SDKDownload? = nil) throws {
    guard toolchainMatches(pins), !sdkInstalled(pins) else { return }  // the SDK installs into the active toolchain
    guard confirm("Install the Swift SDK for Android (\(pins.sdkName))?", options) else { return }
    if let download {
        download.process.waitUntilExit()
        // A local archive gets no --checksum from swift sdk install, so check it here.
        if download.process.terminationStatus == 0, let expected = pins.sdkChecksum, sha256(of: download.file) == expected {
            try run([swift, "sdk", "install", download.file])
            try? FileManager.default.removeItem(atPath: download.file)
            return
        }
        print("The SDK archive fetched in the background was not usable; fetching it again.")
    }
    try run([swift, "sdk", "install", pins.sdkURL] + (pins.sdkChecksum.map { ["--checksum", $0] } ?? []))
}

func sdkManager() -> String? {
    guard let home = try? androidHome() else { return nil }
    let latest = "\(home)/cmdline-tools/latest/bin/sdkmanager"
    if FileManager.default.isExecutableFile(atPath: latest) { return latest }
    let versions = (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/cmdline-tools")) ?? []
    for version in versions {
        let path = "\(home)/cmdline-tools/\(version)/bin/sdkmanager"
        if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return output(["which", "sdkmanager"])
}

func ensureNDK(_ pins: Pins, _ options: SetupOptions) throws {
    guard ndkPath(pins) == nil, let ndk = pins.ndk else { return }
    guard let manager = sdkManager() else {
        print("No sdkmanager found, so the NDK cannot be installed. Install the Android command-line tools (or Android Studio) and set ANDROID_HOME.")
        return
    }
    guard confirm("Install the Android NDK \(ndk) (about 1 GB)?", options) else { return }
    try run(["sh", "-c", "yes | '\(manager)' --install 'ndk;\(ndk)'"])
}

func ensureLinked(_ pins: Pins, _ options: SetupOptions) throws {
    guard !sdkLinked(pins), let bundle = sdkBundle(pins), let ndk = ndkPath(pins) else { return }
    try run(["env", "ANDROID_NDK_HOME=\(ndk)", "bash", "\(bundle)/scripts/setup-android-sdk.sh"], quiet: true)
}

// MARK: - The verb

func setup(_ arguments: [String]) throws {
    let options = try SetupOptions(arguments)
    let pins = try resolvePins(swift: options.swift, config: loadConfig())

    func report() -> Bool {
        var allOK = true
        func line(_ ok: Bool, _ name: String, _ detail: String, required: Bool = true) {
            print("\(ok ? "ok" : (required ? "--" : "..")) \(name): \(detail)")
            if !ok && required { allOK = false }
        }
        let swiftOK = toolchainMatches(pins)
        line(swiftOK, "Swift \(pins.swift)", swiftOK ? "active" : "active toolchain is \((output([swift, "--version"]) ?? "missing").split(separator: "\n").first ?? "missing") (needs a swift.org \(pins.swift), not Xcode's)")
        line(sdkInstalled(pins), "Swift SDK for Android", sdkInstalled(pins) ? pins.sdkName : "\(pins.sdkName) is not installed")
        line(ndkPath(pins) != nil, "Android NDK \(pins.ndk ?? "")", ndkPath(pins) ?? "not installed under ANDROID_HOME")
        line(sdkLinked(pins), "SDK linked to the NDK", sdkLinked(pins) ? "yes" : "run swift android setup")
        let major = jdkMajor()
        line((major ?? 0) >= 17, "JDK 17 or newer", major.map { "javac \($0)" } ?? "javac not found (brew install openjdk@25, or apt install openjdk-21-jdk)")
        line(verbLinked(), "`swift android` and `swift jvm`", verbLinked() ? "linked into the toolchain" : "not linked; swift-android install")
        line(output(["adb", "version"]) != nil, "adb", output(["adb", "version"]) != nil ? "found" : "not found (only needed for swift android run)", required: false)
        return allOK
    }

    if options.check { exit(report() ? 0 : 1) }

    let download = startSDKDownload(pins, options)
    try timed("toolchain") { try ensureToolchain(pins, options) }
    try timed("Swift SDK") { try ensureSDK(pins, options, download: download) }
    download?.process.terminate()  // a no-op when it finished; stops it when the SDK was not needed
    try timed("NDK") { try ensureNDK(pins, options) }
    try timed("link") { try ensureLinked(pins, options) }
    if toolchainMatches(pins), !verbLinked() { try install() }

    // GitHub Actions: leave the next steps what they need. Each step is a new shell, so a toolchain
    // switched to here is invisible to them unless its directory goes on PATH.
    if let file = ProcessInfo.processInfo.environment["GITHUB_PATH"], let bin = swiftlyBinDirectory(swiftlyPath()),
       let handle = FileHandle(forWritingAtPath: file) {
        handle.seekToEndOfFile()
        handle.write(Data((bin + "\n").utf8))
        handle.closeFile()
    }
    if let file = ProcessInfo.processInfo.environment["GITHUB_ENV"], let home = try? androidHome() {
        var lines = "ANDROID_HOME=\(home)\n"
        if let ndk = ndkPath(pins) { lines += "ANDROID_NDK_HOME=\(ndk)\n" }
        if let handle = FileHandle(forWritingAtPath: file) {
            handle.seekToEndOfFile()
            handle.write(Data(lines.utf8))
            handle.closeFile()
        }
    }
    exit(report() ? 0 : 1)
}
