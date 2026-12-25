import Foundation

// `swift android wrap` and `swift jvm wrap`: Swift wrappers for Java classes, written by swift-java's wrap-java.
//
// The classes a target wraps are listed in Sources/<target>/swift-java.config, swift-java's own
// format. This verb adds to that list and regenerates Sources/<target>/Generated.

/// `android.view.View$OnClickListener` → `View.OnClickListener`
func swiftName(forJavaClass name: String) -> String {
    (name.split(separator: ".").last.map(String.init) ?? name).replacingOccurrences(of: "$", with: ".")
}

/// Runs a command and returns everything it printed, and whether it succeeded.
func capture(_ command: [String]) -> (text: String, succeeded: Bool) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    process.standardOutput = pipe
    process.standardError = pipe
    guard (try? process.run()) != nil else { return ("could not run \(command[0])", false) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (String(decoding: data, as: UTF8.self), process.terminationStatus == 0)
}

/// swift-java rejects a colon-joined list ("Classpath element must not contain `:`"): one --cp per jar.
func classpathArguments(_ classpath: [String]) -> [String] {
    classpath.flatMap { $0.split(separator: ":") }.flatMap { ["--cp", String($0)] }
}

/// The compiler adds "bridge" methods to a class whose superclass overrides a method with a narrower
/// result. swift-java wraps them like any other, and Swift rejects an override with a wider result.
/// They are inherited anyway, so they are taken out. `listing` is what `javap -v` prints; the result is
/// signatures as swift-java writes them: `public pkg.Result pkg.Class$Nested.name(int,long)`.
func bridgeSignatures(in listing: String) -> Set<String> {
    var current = "", method: String?, found: Set<String> = []
    for line in listing.split(separator: "\n") {
        if let match = line.firstMatch(of: /^  this_class: .*\/\/ (\S+)/) {
            current = String(match.1).replacingOccurrences(of: "/", with: ".")
        } else if line.hasPrefix("  "), !line.hasPrefix("   "), line.hasSuffix(";") {
            method = String(line)
        } else if let declaration = method, line.hasPrefix("    flags: ") {
            if line.contains("ACC_BRIDGE"), let match = declaration.firstMatch(of: /^  (.*) ([\w$]+)\((.*?)\)/) {
                found.insert("\(match.1) \(current).\(match.2)(\(match.3.replacingOccurrences(of: ", ", with: ",")))")
            }
            method = nil
        }
    }
    return found
}

/// Generated Swift without the methods whose Java signature, in their documentation, is in `signatures`,
/// and without a method `x()` beside a field `x`: Java allows both, Swift only one, and the field stays.
func removingMethods(_ signatures: Set<String>, from source: String) -> String {
    let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
    var fields: Set<String> = [], type: Substring = ""
    for line in lines {
        if line.hasSuffix("{"), !line.hasPrefix(" ") { type = line }
        if let match = line.firstMatch(of: /^  public var (`?\w+`?):/) { fields.insert("\(type)\(match.1)") }
    }
    var kept: [Substring] = [], start: Int?, drop = false
    for line in lines {
        let text = line.drop { $0 == " " }
        if line.hasSuffix("{"), !line.hasPrefix(" ") { type = line }
        if let match = text.firstMatch(of: /^(?:open|public) func (`?\w+`?)\(\)/), fields.contains("\(type)\(match.1)") { drop = true }
        if text.hasPrefix("/// Java method `") { (start, drop) = (kept.count, false) }
        if text.hasPrefix("/// "), signatures.contains(String(text.dropFirst(4))) { drop = true }
        kept.append(line)
        if !text.hasPrefix("///"), text.contains("func "), let from = start {
            if drop { kept.removeSubrange(from...) }
            start = nil
        }
    }
    return kept.joined(separator: "\n")
}

/// `javap -v` for the classes and the classes nested in them, which swift-java wraps along with them.
func describe(_ classes: [String], classpath: [String]) -> String {
    let javap = ["javap", "-v", "-cp", classpath.joined(separator: ":")]
    let outer = output(javap + classes) ?? ""
    let nested = Set(outer.matches(of: /=\s*class (\S+)\s+of class (\S+)/).map { (String($0.1), String($0.2)) }
        .filter { classes.contains($0.1.replacingOccurrences(of: "/", with: ".")) }
        .map { $0.0.replacingOccurrences(of: "/", with: ".") }).subtracting(classes)
    return nested.isEmpty ? outer : outer + "\n" + (output(javap + nested.sorted()) ?? "")
}

/// `classpath` turns what --cp gave into the jars to look in.
func wrap(_ arguments: [String], classpath resolve: ([String]) throws -> [String]) throws {
    var classpath: [String] = [], classes: [String] = [], target: String?
    var rest = arguments[...]
    while let argument = rest.popFirst() {
        if argument == "--cp" || argument == "--classpath" {
            guard let value = rest.popFirst() else { throw Failure(message: "\(argument) needs a value") }
            classpath += value.split(separator: ":").map(String.init)
        } else if target == nil {
            target = argument
        } else {
            classes.append(argument)
        }
    }
    guard let target else { throw Failure(message: "wrap needs a target name\n\n\(usage)") }
    classpath = try resolve(classpath)
    let fm = FileManager.default
    let directory = "Sources/\(target)"
    guard fm.fileExists(atPath: directory) else { throw Failure(message: "no target at \(directory)") }

    // Add the new classes to the target's list.
    let configPath = "\(directory)/swift-java.config"
    var config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: configPath)))) as? [String: Any] ?? [:]
    var listed = config["classes"] as? [String: String] ?? [:]
    for name in classes where listed[name] == nil { listed[name] = swiftName(forJavaClass: name) }
    guard !listed.isEmpty else { throw Failure(message: "name at least one Java class to wrap, e.g. android.widget.Toast") }
    config["classes"] = listed
    try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        .write(to: URL(fileURLWithPath: configPath))

    // The generator is swift-java's own, built from the version the package resolved.
    let checkout = ".build/checkouts/swift-java"
    if !fm.fileExists(atPath: checkout) { try run([swift, "package", "resolve"], quiet: true) }
    guard fm.fileExists(atPath: checkout) else {
        throw Failure(message: "this package does not depend on swift-java, which the wrappers need")
    }
    print("Building swift-java's generator…")
    let build = [swift, "build", "--package-path", checkout, "--product", "swift-java"]
    try run(build, quiet: true)
    guard let bin = output(build + ["--show-bin-path"]) else { throw Failure(message: "could not find swift-java's build products") }

    let generated = "\(directory)/Generated"
    try? fm.removeItem(atPath: generated)
    let result = capture([
        "\(bin)/swift-java", "wrap-java", "--swift-module", target, "--config", configPath,
        "--depends-on", "SwiftJava=\(checkout)/Sources/SwiftJava/swift-java.config",
        "-o", generated,
    ] + classpathArguments(classpath))
    guard result.succeeded else { throw Failure(message: result.text) }
    let bridges = bridgeSignatures(in: describe(listed.keys.sorted(), classpath: classpath))
    for file in files(under: generated, withExtension: "swift") {
        try removingMethods(bridges, from: String(contentsOfFile: file, encoding: .utf8)).write(toFile: file, atomically: true, encoding: .utf8)
    }

    // Methods are left out when a type they use is not wrapped. Say which classes would unlock the most.
    var missing: [String: Int] = [:]
    for match in result.text.matches(of: /Java class '([^']+)' has not been translated/) { missing[String(match.1), default: 0] += 1 }
    print("Wrote \(files(under: generated, withExtension: "swift").count) files for \(listed.count) classes to \(generated)")
    let top = missing.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(8)
    if !top.isEmpty {
        print("\(missing.values.reduce(0, +)) methods and fields were skipped. Wrapping these would add the most:")
        for (name, count) in top { print("  \(name)  (\(count))") }
    }
}
