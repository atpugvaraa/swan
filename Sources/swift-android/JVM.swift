import Foundation

// `swift jvm`: Swift inside a Java program on this computer. Nothing here knows about Android, or
// about any one program; what is particular to a project is in its swan.json:
//
//     {
//       "jvm": {
//         "home": "/path/to/a/jdk",         the Java to run with (default: JAVA_HOME, else PATH)
//         "release": 21,                    the Java version to compile for (default: that Java's)
//         "classpath": ["libs/a.jar"],      jars, or .txt files that list jars
//         "main": "com.example.Main",       the class `swift jvm run` starts
//         "options": ["-Xmx2G"],            for java itself
//         "arguments": ["--verbose"]        for the program
//       }
//     }
//
// `${jar}` is the built jar, `${package}` the package's directory, and any other `${NAME}` comes
// from the environment. A package may also have JVM/java/ (sources) and JVM/resources/ (files that
// go into the jar as they are).

let jvmUsage = """
    USAGE: swift jvm <verb>

      wrap <target> [--cp JAR]... [java.class ...]
          Write Swift wrappers for Java classes into Sources/<target>/Generated. Classes come from
          swan.json's classpath and --cp. New classes are added to the target's swift-java.config;
          with none named, the list is regenerated.

      jar <product> [swift build options]
          Build a dynamic library product for this computer, and pack the Java it generates, JVM/java
          and JVM/resources into <product>.jar. stdout is the jar's path. The Swift library is not
          inside: Java finds it through java.library.path.

      run [swift build options] <product> [arguments]
          Do that, then start swan.json's "main" class with the jar, the classpath and the Swift
          library in place.

    Settings are in swan.json, under "jvm": home, release, classpath, main, options, arguments.
    """

struct JVMSettings: Equatable {
    var home: String?
    var release: Int?
    var classpath: [String] = []
    var main: String?
    var options: [String] = []
    var arguments: [String] = []

    /// `config` is the whole swan.json. A misspelled or mistyped setting is an error, not a silent default.
    init(_ config: [String: Any]) throws {
        guard let section = config["jvm"] else { return }
        guard let jvm = section as? [String: Any] else { throw Failure(message: "\"jvm\" in swan.json must be an object") }
        func value<T>(_ key: String, _ kind: String) throws -> T? {
            guard let found = jvm[key] else { return nil }
            guard let typed = found as? T else { throw Failure(message: "\"\(key)\" in swan.json must be \(kind)") }
            return typed
        }
        let known = ["home", "release", "classpath", "main", "options", "arguments"]
        if let unknown = jvm.keys.sorted().first(where: { !known.contains($0) }) {
            throw Failure(message: "swan.json has no \"jvm\" setting named \"\(unknown)\". There are: \(known.joined(separator: ", "))")
        }
        home = try value("home", "a string")
        release = try value("release", "a number")
        classpath = try value("classpath", "a list of strings") ?? []
        main = try value("main", "a string")
        options = try value("options", "a list of strings") ?? []
        arguments = try value("arguments", "a list of strings") ?? []
    }

    static func load() throws -> JVMSettings {
        guard let data = FileManager.default.contents(atPath: "swan.json") else { return try JVMSettings([:]) }
        guard let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(message: "swan.json is not valid JSON")
        }
        return try JVMSettings(config)
    }
}

/// Replaces each `${NAME}`. An unknown name is an error: an empty string would become a wrong path.
func expand(_ text: String, _ variables: [String: String]) throws -> String {
    var result = "", rest = text[...]
    while let match = rest.firstMatch(of: /\$\{(\w+)\}/) {
        guard let value = variables[String(match.1)] else {
            throw Failure(message: "swan.json uses ${\(match.1)}, which is not set")
        }
        result += rest[..<match.range.lowerBound] + value
        rest = rest[match.range.upperBound...]
    }
    return result + rest
}

func jvmVariables(jar: String? = nil) -> [String: String] {
    var variables = ProcessInfo.processInfo.environment
    variables["package"] = FileManager.default.currentDirectoryPath
    variables["jar"] = jar
    return variables
}

/// The classpath's jars and directories. A `.txt` entry lists more, separated by `:` or newlines.
func classpathEntries(_ entries: [String], _ variables: [String: String]) throws -> [String] {
    try entries.flatMap { entry -> [String] in
        let path = try expand(entry, variables)
        guard path.hasSuffix(".txt") else { return [path] }
        guard let list = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw Failure(message: "cannot read the classpath list \(path)")
        }
        return try classpathEntries(list.split { $0 == ":" || $0.isNewline }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, variables)
    }.map { path in
        guard FileManager.default.fileExists(atPath: path) else { throw Failure(message: "not on this computer: \(path)") }
        return path
    }
}

/// Some jars carry the jars they are made of. Java's own tools do not look inside those, so for
/// compiling and wrapping they are unpacked and put on the classpath too.
func unpackingNestedJars(_ classpath: [String]) throws -> [String] {
    try classpath.flatMap { path -> [String] in
        guard path.hasSuffix(".jar"), let listing = output(["unzip", "-Z1", path]) else { return [path] }
        guard listing.split(separator: "\n").contains(where: { $0.hasSuffix(".jar") }) else { return [path] }
        let directory = ".build/swan-jars/" + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try run(["unzip", "-o", "-q", "-j", path, "*.jar", "-d", directory], quiet: true)
        return [path] + files(under: directory, withExtension: "jar")
    }
}

/// `name` from the settings' home, JAVA_HOME or PATH.
func javaTool(_ name: String, _ settings: JVMSettings) throws -> String {
    let home = try settings.home.map { try expand($0, jvmVariables()) } ?? ProcessInfo.processInfo.environment["JAVA_HOME"]
    guard let home else { return name }
    let path = "\(home)/bin/\(name)"
    return FileManager.default.isExecutableFile(atPath: path) ? path : name  // a runtime without a compiler
}

/// Builds the product and its jar. Returns the jar's path and the directory with the Swift library.
func buildJar(product: String, buildArguments: [String], settings: JVMSettings) throws -> (jar: String, libraries: String) {
    let fm = FileManager.default
    let build = [swift, "build"] + buildArguments + ["--product", product]
    try run(build)
    guard let products = output(build + ["--show-bin-path"]) else { throw Failure(message: "could not find the build products") }

    let java = try javaTool("java", settings)
    guard let release = settings.release ?? javaMajor(capture([java, "-version"]).text) else {
        throw Failure(message: "no Java found. Install a JDK, or set \"home\" under \"jvm\" in swan.json.")
    }
    let source = fm.currentDirectoryPath + "/JVM"
    let stage = "\(products)/\(product).jar-stage", jar = "\(products)/\(product).jar"
    try? fm.removeItem(atPath: stage)
    try fm.createDirectory(atPath: stage, withIntermediateDirectories: true)
    let classpath = try unpackingNestedJars(classpathEntries(settings.classpath, jvmVariables()))
    _ = try compileJava(from: source, into: stage, classpath: classpath.joined(separator: ":"), release: "\(release)", javac: javaTool("javac", settings))

    var contents = ["-C", stage, "."]
    if fm.fileExists(atPath: "\(source)/resources") { contents += ["-C", "\(source)/resources", "."] }
    try run([try javaTool("jar", settings), "--create", "--file", jar] + contents)
    return (jar, products)
}

/// The `java` command that starts the program. `extra` are the arguments typed after the product.
func javaCommand(java: String, settings: JVMSettings, jar: String, libraries: String, classpath: [String], extra: [String],
                 variables: [String: String]) throws -> [String] {
    guard let main = settings.main else {
        throw Failure(message: "which class should Java start? Set \"main\" under \"jvm\" in swan.json.")
    }
    // One step at a time: older compilers give up on this as a single expression.
    var command = [java, "--enable-native-access=ALL-UNNAMED", "-Djava.library.path=\(libraries)"]
    command += try settings.options.map { try expand($0, variables) }
    command += ["-cp", ([jar] + classpath).joined(separator: ":"), main]
    command += try settings.arguments.map { try expand($0, variables) }
    return command + extra
}

func jvm(_ arguments: [String]) throws {
    let rest = Array(arguments.dropFirst())
    switch arguments.first {
    case "wrap":
        let settings = try JVMSettings.load()
        try wrap(rest, classpath: { given in
            let all = try unpackingNestedJars(classpathEntries(settings.classpath + given, jvmVariables()))
            guard !all.isEmpty else { throw Failure(message: "which jar are the classes in? Pass --cp, or set \"classpath\" under \"jvm\" in swan.json.") }
            return all
        })
    case "jar":
        childOutputToStandardError = true
        let invocation = try aarInvocation(Invocation(rest, takesProduct: true))
        guard let product = invocation.product else { throw Failure(message: "name a product\n\n\(jvmUsage)") }
        print(try buildJar(product: product, buildArguments: invocation.buildArguments, settings: .load()).jar)
    case "run":
        let invocation = try Invocation(rest, takesProduct: true), settings = try JVMSettings.load()
        guard let product = invocation.product else { throw Failure(message: "name a product\n\n\(jvmUsage)") }
        let built = try buildJar(product: product, buildArguments: invocation.buildArguments, settings: settings)
        let variables = jvmVariables(jar: built.jar)
        try run(javaCommand(java: javaTool("java", settings), settings: settings, jar: built.jar, libraries: built.libraries,
                            classpath: classpathEntries(settings.classpath, variables), extra: invocation.programArguments, variables: variables))
    default: print(jvmUsage)
    }
}
