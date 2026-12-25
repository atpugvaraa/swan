import Foundation

// An app is a package whose product is a dynamic library, with an `Android/` directory beside
// Package.swift:
//
//     Android/AndroidManifest.xml   required
//     Android/java/                 optional Java sources (Swift subclasses of Java classes need none)
//     Android/res/                  optional resources
//
// The APK is assembled with the Android SDK's own build tools. There is no Gradle project.

/// The Android SDK: `ANDROID_HOME`, or where Android Studio puts it.
func androidHome() throws -> String {
    let environment = ProcessInfo.processInfo.environment
    let guesses = [NSHomeDirectory() + "/Library/Android/sdk", NSHomeDirectory() + "/Android/Sdk"]  // Android Studio on macOS, on Linux
    let home = environment["ANDROID_HOME"] ?? environment["ANDROID_SDK_ROOT"]
        ?? guesses.first { FileManager.default.fileExists(atPath: $0) } ?? guesses[0]
    guard FileManager.default.fileExists(atPath: home) else {
        throw Failure(message: "no Android SDK at \(home). Set ANDROID_HOME.")
    }
    return home
}

/// The highest-numbered entry of a versioned SDK directory, e.g. `build-tools/37.0.0`.
func newest(in directory: String) throws -> String {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    guard let name = names.filter({ !$0.hasPrefix(".") }).max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else {
        throw Failure(message: "\(directory) is empty. Install it with Android Studio's SDK Manager.")
    }
    return "\(directory)/\(name)"
}

func files(under directory: String, withExtension ext: String) -> [String] {
    guard let walker = FileManager.default.enumerator(atPath: directory) else { return [] }
    return walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".\(ext)") }.sorted().map { "\(directory)/\($0)" }
}

/// Builds `<product>.apk` from the built libraries and the package's `Android/` directory, then
/// installs and launches it.
func runApp(product: String, abi: String, api: String, libraries: [String], products: String) throws {
    let fm = FileManager.default
    let source = fm.currentDirectoryPath + "/Android"
    let manifest = "\(source)/AndroidManifest.xml"
    guard fm.fileExists(atPath: manifest) else {
        throw Failure(message: "\(product) is a library, so it runs as an app, and an app needs Android/AndroidManifest.xml")
    }
    let home = try androidHome()
    let tools = try newest(in: "\(home)/build-tools")
    let androidJar = try newest(in: "\(home)/platforms") + "/android.jar"

    // Everything is staged under the build directory, laid out as it will be inside the APK.
    let stage = "\(products)/\(product).apk-stage"
    let apk = "\(products)/\(product).apk"
    try? fm.removeItem(atPath: stage)
    try fm.createDirectory(atPath: "\(stage)/lib/\(abi)", withIntermediateDirectories: true)
    for library in libraries {
        try fm.copyItem(atPath: library, toPath: "\(stage)/lib/\(abi)/\(URL(fileURLWithPath: library).lastPathComponent)")
    }

    // Java sources: javac to .class, d8 to classes.dex.
    var contents = ["lib"]
    if try compileJava(from: source, into: "\(stage)/classes", classpath: androidJar) {
        try run(["\(tools)/d8", "--lib", androidJar, "--min-api", api, "--output", stage]
            + files(under: "\(stage)/classes", withExtension: "class"))
        contents.append("classes.dex")
    }

    // Manifest and resources: aapt2 writes the APK, then the libraries and dex are zipped into it.
    var link = ["\(tools)/aapt2", "link", "-o", "\(stage)/unaligned.apk", "--manifest", manifest, "-I", androidJar,
                "--min-sdk-version", api, "--target-sdk-version", api]
    if fm.fileExists(atPath: "\(source)/res") {
        try run(["\(tools)/aapt2", "compile", "--dir", "\(source)/res", "-o", "\(stage)/res.zip"])
        link.append("\(stage)/res.zip")
    }
    try run(link)
    // ponytail: stored, not compressed (-0): a debug APK that builds fast. Compress for release when there is one.
    try run(["sh", "-c", "cd '\(stage)' && zip -q -r -0 unaligned.apk \(contents.joined(separator: " "))"])
    try run(["\(tools)/zipalign", "-f", "-P", "16", "4", "\(stage)/unaligned.apk", apk])

    // The debug keystore is the one Android Studio and Gradle already use; its password is public.
    let keystore = NSHomeDirectory() + "/.android/debug.keystore"
    if !fm.fileExists(atPath: keystore) {
        try fm.createDirectory(atPath: NSHomeDirectory() + "/.android", withIntermediateDirectories: true)
        try run(["keytool", "-genkeypair", "-keystore", keystore, "-storepass", "android", "-keypass", "android",
                 "-alias", "androiddebugkey", "-dname", "CN=Android Debug,O=Android,C=US", "-keyalg", "RSA", "-validity", "10000"],
                quiet: true)
    }
    try run(["\(tools)/apksigner", "sign", "--ks", keystore, "--ks-pass", "pass:android", apk])

    guard let package = output(["\(tools)/aapt2", "dump", "packagename", apk]) else {
        throw Failure(message: "could not read the package name from \(manifest)")
    }
    try run(["adb", "install", "-r", apk], quiet: true)
    // Starts whichever activity the manifest marks as the launcher.
    try run(["adb", "shell", "monkey", "-p", package, "-c", "android.intent.category.LAUNCHER", "1"], quiet: true)
    print("\(apk)\nLaunched \(package). Logs: adb logcat --pid=$(adb shell pidof \(package))")
}

/// `aarch64` (what a triple wants) to `arm64-v8a` (the directory an APK wants).
func abi(forArch arch: String) -> String {
    ["aarch64": "arm64-v8a", "armv7": "armeabi-v7a"][arch] ?? arch
}

/// Compiles every Java source the package has or generated. False when there is none.
func compileJava(from source: String, into classes: String, classpath: String, release: String = "17", javac: String = "javac",
                 extraSources: [String] = []) throws -> Bool {
    let fm = FileManager.default
    var java = files(under: "\(source)/java", withExtension: "java") + extraSources
    // Java subclasses the build plugin wrote for Swift classes. Other configurations leave their
    // own copies behind, so take the one this build just wrote.
    let generated = (output(["find", ".build", "-type", "d", "-name", "swan-java", "-not", "-path", "*/checkouts/*"]) ?? "")
        .split(separator: "\n").map(String.init)
    let modified = { (path: String) in (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast }
    if let newest = generated.max(by: { modified($0) < modified($1) }) {
        java += files(under: newest, withExtension: "java")
    }
    // Java bindings swift-java's JExtractSwiftPlugin wrote for the package's Swift API, and the
    // SwiftKit classes they are built on, compiled from source: nothing to publish to Maven first.
    let extracted = (output(["find", ".build/plugins", "-type", "d", "-path", "*JExtractSwiftPlugin/src/generated/java"]) ?? "")
        .split(separator: "\n").map(String.init)
    if !extracted.isEmpty {
        for directory in extracted { java += files(under: directory, withExtension: "java") }
        java += files(under: ".build/checkouts/swift-java/SwiftKitCore/src/main/java", withExtension: "java")
    }
    guard !java.isEmpty else { return false }
    try run([javac, "--release", release, "-Xlint:-options", "-classpath", classpath, "-d", classes] + java)
    return true
}

/// What `swift android aar` takes besides swift build's own options.
struct AarOptions: Equatable {
    var output: String?  // where to write the .aar, a file or a directory
    var installTo: String?  // a directory to copy it to, e.g. a Gradle app's libs
    var isStatic: Bool
    /// The rest, for swift build, with the static standard library (and the libraries it needs) added.
    var buildArguments: [String]
}

/// A package that uses URLSession links libcurl, which needs OpenSSL and zlib. With the static
/// standard library nothing links them for it, so the library is left with ~140 undefined symbols and
/// fails when Android loads it. Adding them is harmless to a package that does not use them.
let staticLinkLibraries = ["-Xlinker", "-lssl", "-Xlinker", "-lcrypto", "-Xlinker", "-lz"]

func aarOptions(_ arguments: [String]) throws -> AarOptions {
    var rest = arguments[...], kept: [String] = [], output: String?, installTo: String?, dynamic = false
    while let argument = rest.popFirst() {
        switch argument {
        case "--output", "--install-to":
            guard let value = rest.popFirst() else { throw Failure(message: "\(argument) needs a value") }
            if argument == "--output" { output = value } else { installTo = value }
        case "--dynamic-stdlib": dynamic = true
        default: kept.append(argument)
        }
    }
    if !dynamic {
        if !kept.contains("--static-swift-stdlib") { kept.append("--static-swift-stdlib") }
        if !kept.contains("-lssl") { kept += staticLinkLibraries }
    }
    return AarOptions(output: output, installTo: installTo, isStatic: !dynamic, buildArguments: kept)
}

/// `--output foo.aar` is that file; anything else is a directory to put `<product>.aar` in. (A path with
/// no extension used to be handed to zip, which appended `.zip`.)
func aarDestination(output: String, product: String) -> String {
    if output.hasSuffix(".aar") { return output }
    let directory = output.count > 1 && output.hasSuffix("/") ? String(output.dropLast()) : output
    return "\(directory)/\(product).aar"
}

/// `-c release`, `--configuration release` or `--configuration=release`.
func isRelease(_ arguments: [String]) -> Bool {
    for (index, argument) in arguments.enumerated() {
        if argument == "--configuration=release" { return true }
        if ["-c", "--configuration"].contains(argument), arguments.indices.contains(index + 1), arguments[index + 1] == "release" { return true }
    }
    return false
}

/// `swift android aar Product -c release --static-swift-stdlib`: nothing runs, so words after the
/// product are more options, not a program's arguments.
func aarInvocation(_ parsed: Invocation) throws -> Invocation {
    var invocation = parsed
    let trailing = try Invocation(parsed.programArguments, takesProduct: false)
    invocation.buildArguments += trailing.buildArguments
    invocation.arch = trailing.arch ?? parsed.arch
    if trailing.api != "28" { invocation.api = trailing.api }  // 28 is the default
    invocation.programArguments = []
    return invocation
}

/// The rules an app's R8 needs for this library. Swift finds Java classes by name, and Java finds
/// Swift through native methods named after their class, so neither may be renamed or removed.
func consumerProguardRules(package extra: String?) -> String {
    var rules = """
        # Added by swift android aar.
        -keepclasseswithmembernames class * { native <methods>; }
        -keep class swan.** { *; }

        """
    if let extra, !extra.isEmpty { rules += "\n# From the package's Android/proguard.txt\n\(extra)\n" }
    return rules
}

/// `package="..."` of an AndroidManifest.xml.
func manifestPackage(_ xml: String) -> String? {
    xml.firstMatch(of: /<manifest[^>]*\spackage="([^"]+)"/).map { String($0.1) }
}

/// A Java class that loads the Swift libraries in the order they need, so an app does not have to
/// know that libc++_shared.so goes first.
func loaderSource(package: String, product: String) -> (name: String, source: String) {
    let name = product.filter { $0.isLetter || $0.isNumber || $0 == "_" } + "Loader"
    return (name, """
        package \(package);

        /** Loads \(product) and what it needs. Call once, before the first native call. */
        public final class \(name) {
            private static boolean loaded;

            private \(name)() {}

            public static synchronized void load() {
                if (loaded) return;
                System.loadLibrary("c++_shared");
                System.loadLibrary("\(product)");
                loaded = true;
            }
        }

        """)
}

/// Where the unstripped libraries go: `Product.aar` → `Product.symbols`.
func symbolsDirectory(forArchive archive: String) -> String {
    (archive.hasSuffix(".aar") ? String(archive.dropLast(4)) : archive) + ".symbols"
}

func aar(_ arguments: [String]) throws {
    let options = try aarOptions(arguments)
    // stdout is the archive's path, so a script can capture it; everything else goes to stderr.
    childOutputToStandardError = true
    let invocation = try aarInvocation(try Invocation(options.buildArguments, takesProduct: true))
    let built = try buildProduct(invocation)
    let fm = FileManager.default
    let source = fm.currentDirectoryPath + "/Android"
    let home = try androidHome()
    let androidJar = try newest(in: "\(home)/platforms") + "/android.jar"
    let abi = abi(forArch: built.arch)

    let stage = "\(built.products)/\(built.product).aar-stage"
    var archive = "\(built.products)/\(built.product).aar"
    if let output = options.output {
        archive = aarDestination(output: output, product: built.product)
        try fm.createDirectory(atPath: URL(fileURLWithPath: archive).deletingLastPathComponent().path, withIntermediateDirectories: true)
    }
    try? fm.removeItem(atPath: stage)
    try? fm.removeItem(atPath: archive)
    try fm.createDirectory(atPath: "\(stage)/jni/\(abi)", withIntermediateDirectories: true)
    try fm.createDirectory(atPath: "\(stage)/classes", withIntermediateDirectories: true)

    // Release builds are stripped: debug info is most of a Swift library's size. llvm-strip sits
    // in the NDK that the SDK's sysroot links to. The unstripped libraries are kept beside the
    // archive, for ndk-stack and a debugger, when a native crash needs a symbol name.
    let ndkLibraries = URL(fileURLWithPath: built.libraries[0]).deletingLastPathComponent().resolvingSymlinksInPath()
    let strip = ndkLibraries.appendingPathComponent("../../../../bin/llvm-strip").standardized.path
    let release = isRelease(invocation.buildArguments)
    let symbols = symbolsDirectory(forArchive: archive)
    if release {
        try? fm.removeItem(atPath: symbols)
        try fm.createDirectory(atPath: "\(symbols)/\(abi)", withIntermediateDirectories: true)
    }
    for library in built.libraries + built.runtime {
        let name = URL(fileURLWithPath: library).lastPathComponent
        if release, name != "libc++_shared.so" {
            try run([strip, "-o", "\(stage)/jni/\(abi)/\(name)", library])
            try fm.copyItem(atPath: library, toPath: "\(symbols)/\(abi)/\(name)")
        } else {
            try fm.copyItem(atPath: library, toPath: "\(stage)/jni/\(abi)/\(name)")
        }
    }

    // The manifest names the library's package, which the loader class lives in.
    let manifest: String
    if fm.fileExists(atPath: "\(source)/AndroidManifest.xml") {
        manifest = try String(contentsOfFile: "\(source)/AndroidManifest.xml", encoding: .utf8)
    } else {
        manifest = """
            <?xml version="1.0" encoding="utf-8"?>
            <manifest xmlns:android="http://schemas.android.com/apk/res/android" package="swift.\(built.product.lowercased())">
                <uses-sdk android:minSdkVersion="\(invocation.api)" />
            </manifest>

            """
    }
    try manifest.write(toFile: "\(stage)/AndroidManifest.xml", atomically: true, encoding: .utf8)

    let loader = loaderSource(package: manifestPackage(manifest) ?? "swift.\(built.product.lowercased())", product: built.product)
    try fm.createDirectory(atPath: "\(stage)/loader", withIntermediateDirectories: true)
    try loader.source.write(toFile: "\(stage)/loader/\(loader.name).java", atomically: true, encoding: .utf8)
    _ = try compileJava(from: source, into: "\(stage)/classes", classpath: androidJar, extraSources: ["\(stage)/loader/\(loader.name).java"])
    try run(["jar", "--create", "--file", "\(stage)/classes.jar", "-C", "\(stage)/classes", "."])
    try fm.removeItem(atPath: "\(stage)/classes")
    try fm.removeItem(atPath: "\(stage)/loader")

    let own = (try? String(contentsOfFile: "\(source)/proguard.txt", encoding: .utf8))
    try consumerProguardRules(package: own).write(toFile: "\(stage)/proguard.txt", atomically: true, encoding: .utf8)
    if fm.fileExists(atPath: "\(source)/assets") { try fm.copyItem(atPath: "\(source)/assets", toPath: "\(stage)/assets") }
    try "".write(toFile: "\(stage)/R.txt", atomically: true, encoding: .utf8)  // Gradle expects one, even empty

    try run(["sh", "-c", "cd '\(stage)' && zip -q -r '\(archive)' ."])
    try fm.removeItem(atPath: stage)

    var result = archive
    if let installTo = options.installTo {
        try fm.createDirectory(atPath: installTo, withIntermediateDirectories: true)
        result = "\(installTo)/\(built.product).aar"
        try? fm.removeItem(atPath: result)
        try fm.copyItem(atPath: archive, toPath: result)
    }
    print(result)
}
