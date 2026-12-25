import Foundation
import Testing
@testable import swift_android

// One test per bug found while building swan. The name says what went wrong.

private func repoFile(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}

private let screenWrappers = ["Screen": "net.minecraft.Screen", "ButtonBuilder": "net.minecraft.Button$Builder"]

// MARK: - Options

/// `swift android aar CisumBridge -c release --static-swift-stdlib` built a debug dynamic library:
/// everything after the product was taken for the program's arguments.
@Test func aarTakesOptionsAfterTheProduct() throws {
    let parsed = try Invocation(["CisumBridge", "-c", "release", "--static-swift-stdlib", "--arch", "x86_64", "--api", "31"], takesProduct: true)
    let invocation = try aarInvocation(parsed)
    #expect(invocation.product == "CisumBridge")
    #expect(invocation.buildArguments == ["-c", "release", "--static-swift-stdlib"])
    #expect(invocation.arch == "x86_64")
    #expect(invocation.api == "31")
    #expect(invocation.programArguments.isEmpty)
}

/// swift-java died with "Classpath element must not contain `:`" on a colon-joined classpath.
@Test func wrapPassesOneClasspathEntryPerJar() {
    #expect(classpathArguments(["a.jar:b.jar", "c.jar"]) == ["--cp", "a.jar", "--cp", "b.jar", "--cp", "c.jar"])
}

// MARK: - Generated subclasses

/// `Screen.init()` is a Swift keyword: the generated call `.init()` did not compile.
@Test func generatedCallsEscapeMethodNamesThatAreSwiftKeywords() throws {
    let subclass = JavaSubclass(name: "Mine", superclass: "Screen", methods: [.init(name: "init", parameters: [], result: nil)])
    let swift = try swiftThunks([subclass], package: "mod", wrappers: screenWrappers)
    #expect(swift.contains(".`init`()"))
    #expect(try javaStub(subclass, package: "mod", library: "Mod", wrappers: screenWrappers).contains("public void init()"))
}

/// A constructor Swift added in an extension (swift-java leaves protected ones out) was not repeated
/// in the Java subclass, so `Screen(Component)` had no Java constructor to call.
@Test func constructorsAddedInExtensionsAreFound() {
    let source = """
        @JavaClass("net.minecraft.Screen") open class Screen: JavaObject {}
        extension Screen {
            public convenience init(_ title: Component?, environment: JNIEnvironment? = nil) {}
        }
        """
    #expect(wrapperConstructors(in: source) == ["Screen": [["Component?"]]])
}

/// `View.OnClickListener` has no wrapper of that name; wrap-java names it by its last component.
@Test func nestedTypesResolveByTheirLastName() throws {
    let wrappers = ["OnClickListener": "android.view.View$OnClickListener"]
    #expect(try javaType("View.OnClickListener?", wrappers: wrappers) == "android.view.View$OnClickListener")
}

/// Java source writes `Button.Builder` where the JVM's own name has a `$`.
@Test func nestedClassesUseDotsInJavaSourceAndDollarsInSignatures() throws {
    let subclass = JavaSubclass(name: "Mine", superclass: "Screen", methods: [.init(name: "use", parameters: ["ButtonBuilder?"], result: nil)])
    let java = try javaStub(subclass, package: "mod", library: "Mod", wrappers: screenWrappers)
    #expect(java.contains("net.minecraft.Button.Builder a0"))
    #expect(try jniDescriptor("ButtonBuilder?", wrappers: screenWrappers) == "Lnet/minecraft/Button$Builder;")
}

/// The generated Swift did not see the imports of the file the class is in: "cannot find type 'Bundle'".
@Test func generatedSwiftRepeatsTheSourceFilesImports() throws {
    let subclass = JavaSubclass(name: "Mine", superclass: "Screen", methods: [])
    let swift = try swiftThunks([subclass], package: "mod", imports: ["import FabricKit", "import Swan"], wrappers: screenWrappers)
    #expect(swift.contains("import FabricKit"))
    #expect(swift.contains("import Swan"))
}

/// `swift build -c release` dropped the internal entry points, on macOS and Android, and Java threw
/// UnsatisfiedLinkError. A public one must not name a wrapper, which may be internal.
@Test func entryPointsArePublicSoOptimizedBuildsKeepThem() throws {
    let subclass = JavaSubclass(name: "Mine", superclass: "Screen", methods: [
        .init(name: "swap", parameters: ["Screen?", "Int32", "String"], result: "Screen?")
    ])
    let swift = try swiftThunks([subclass], package: "mod", wrappers: screenWrappers)
    #expect(swift.contains("public func swan_Mine_0(_ env: JNIEnvironment, _ this: jobject, _ a0: jobject?, _ a1: (Int32).JNIType, _ a2: (String).JNIType) -> jobject? {"))
    #expect(swift.contains("\npublic import SwiftJava\n"))

    let proxy = try repoFile("Sources/Swan/Proxy.swift")
    #expect(proxy.matches(of: /@_cdecl\("Java_\w+"\)\npublic func/).count == proxy.matches(of: /@_cdecl/).count)
}

// MARK: - Install and setup

/// `swift-android install` linked a Cellar path that `brew upgrade` deletes.
@Test func installLinksHomebrewsStablePathNotTheCellar() {
    let cellar = "/opt/homebrew/Cellar/swan/0.1.0/bin/swift-android"
    #expect(stableHomebrewPath(cellar, exists: { $0 == "/opt/homebrew/bin/swift-android" }) == "/opt/homebrew/bin/swift-android")
    #expect(stableHomebrewPath(cellar, exists: { _ in false }) == cellar)
    #expect(stableHomebrewPath("/Users/me/.local/bin/swift-android", exists: { _ in true }) == "/Users/me/.local/bin/swift-android")
}

/// After `swiftly use`, setup kept calling the old `swift` because PATH still listed it first.
@Test func aSwitchedToToolchainComesFirstOnPath() {
    #expect(pathPrepending("/a/bin", to: "/usr/bin:/a/bin:/bin") == "/a/bin:/usr/bin:/bin")
    #expect(pathPrepending("/a/bin", to: "") == "/a/bin")
}

// MARK: - The repository itself

/// The Swift SDK for Android ships a system module named SwiftAndroid. A library of ours with that
/// name failed with "circular dependency between modules 'SwiftAndroid' and 'Android'".
@Test func nothingIsNamedLikeTheSDKsSwiftAndroidModule() throws {
    let manifest = try repoFile("Package.swift")
    #expect(!manifest.contains("\"SwiftAndroid\""))
}

/// `as NSString` does not compile on Linux, where the release is built.
@Test func sourcesAvoidWhatDoesNotCompileOnLinux() throws {
    for file in ["SwiftAndroid", "App", "Subclasses", "Wrap", "Setup", "JVM"] {
        let source = try repoFile("Sources/swift-android/\(file).swift")
        #expect(!source.contains(" as NSString"), "\(file).swift")
        // Swift 6 on Linux: "reference to var 'stdout' is not concurrency-safe".
        #expect(!source.contains("fflush(stdout)"), "\(file).swift")
    }
}

/// install.sh, the workflow and the formula each spell the release asset names; they must agree.
@Test func installScriptWorkflowAndFormulaAgreeOnAssetNames() throws {
    let install = try repoFile("install.sh"), workflow = try repoFile(".github/workflows/release.yml")
    let formula = try repoFile("packaging/homebrew/swan.rb")
    for (asset, matrixName) in [("swan-macos-universal.tar.gz", "macos-universal"), ("swan-linux-x86_64.tar.gz", "linux-x86_64")] {
        #expect(install.contains(asset), "install.sh: \(asset)")
        #expect(formula.contains(asset), "formula: \(asset)")
        #expect(workflow.contains("name: \(matrixName)"), "workflow: \(matrixName)")
    }
    #expect(workflow.contains("swan-${{ matrix.name }}.tar.gz"))
}

/// The tap step fills these in; a placeholder the workflow does not replace ends up in the tap.
@Test func everyFormulaPlaceholderIsFilledByTheWorkflow() throws {
    let formula = try repoFile("packaging/homebrew/swan.rb"), workflow = try repoFile(".github/workflows/release.yml")
    for placeholder in ["@VERSION@", "@MACOS_SHA@", "@LINUX_SHA@"] {
        #expect(formula.contains(placeholder))
        #expect(workflow.contains("s/\(placeholder)/"), "\(placeholder) is never replaced")
    }
}

/// Re-running a release found the formula unchanged, and `git commit` failed on nothing to commit.
@Test func theTapStepSkipsAFormulaThatDidNotChange() throws {
    #expect(try repoFile(".github/workflows/release.yml").contains("git diff --cached --quiet"))
}

/// `swiftly use` without --global-default wrote a .swift-version file into the project directory.
@Test func switchingToolchainNeverWritesIntoTheCurrentDirectory() {
    #expect(swiftlyUseArguments("6.4.2") == ["use", "--global-default", "--assume-yes", "6.4.2"])
}

/// Each CI step is a new shell: setup left swiftly's toolchain off PATH, so the next step used Xcode's Swift.
@Test func ciGetsSwiftlysBinDirectoryOnPath() {
    #expect(swiftlyBinDirectory("/Users/runner/.swiftly/bin/swiftly") == "/Users/runner/.swiftly/bin")
    #expect(swiftlyBinDirectory("swiftly") == nil)  // already on PATH
    #expect(swiftlyBinDirectory(nil) == nil)
}

/// swiftlyPath() returned the bare name `swiftly` once it was on PATH, which has no directory to hand
/// to the next CI step, so setup never wrote GITHUB_PATH and the next step used the runner's own Swift.
@Test func swiftlyIsAlwaysFoundByAbsolutePath() {
    let path = swiftlyPath()
    #expect(path == nil || path!.hasPrefix("/"))
}

// MARK: - aar

/// A static build left ~140 OpenSSL, zlib and curl symbols undefined for any package using URLSession,
/// so the library failed when Android loaded it. aar now links the static standard library and those libraries.
@Test func aarIsStaticWithTheLibrariesURLSessionNeedsByDefault() throws {
    let options = try aarOptions(["Net", "-c", "release"])
    #expect(options.isStatic)
    #expect(options.buildArguments.contains("--static-swift-stdlib"))
    #expect(Array(options.buildArguments.suffix(6)) == ["-Xlinker", "-lssl", "-Xlinker", "-lcrypto", "-Xlinker", "-lz"])
    // Asking for static twice, or for the libraries, does not repeat them.
    let again = try aarOptions(["Net", "--static-swift-stdlib"] + staticLinkLibraries + ["-lssl"])
    #expect(again.buildArguments.filter { $0 == "--static-swift-stdlib" }.count == 1)
    #expect(again.buildArguments.filter { $0 == "-lcrypto" }.count == 1)
}

@Test func aarCanKeepTheDynamicRuntime() throws {
    let options = try aarOptions(["Net", "--dynamic-stdlib"])
    #expect(!options.isStatic)
    #expect(options.buildArguments == ["Net"])
}

/// `--output` and `--install-to` are ours: swift build must not see them, wherever they are written.
@Test func aarOptionsAreTakenOutFromAnywhereOnTheLine() throws {
    let after = try aarOptions(["Net", "--output", "dist", "-c", "release", "--install-to", "app/libs"])
    let before = try aarOptions(["--install-to", "app/libs", "--output", "dist", "Net", "-c", "release"])
    for options in [after, before] {
        #expect(options.output == "dist")
        #expect(options.installTo == "app/libs")
        #expect(!options.buildArguments.contains("--output") && !options.buildArguments.contains("dist"))
        #expect(options.buildArguments.contains("Net"))
    }
    #expect(throws: Failure.self) { try aarOptions(["Net", "--output"]) }
}

/// `--output dist` was handed to zip, which wrote `dist.zip`: a path is a file only when it says `.aar`.
@Test func aarOutputIsAFileOnlyWhenItEndsInAar() {
    #expect(aarDestination(output: "build/Net.aar", product: "Net") == "build/Net.aar")
    #expect(aarDestination(output: "build", product: "Net") == "build/Net.aar")
    #expect(aarDestination(output: "build/", product: "Net") == "build/Net.aar")
}

/// Release was detected by "any argument contains `release`", which `--release-notes` would also satisfy.
@Test func releaseMeansTheConfigurationOption() {
    #expect(isRelease(["-c", "release"]))
    #expect(isRelease(["--configuration", "release"]))
    #expect(isRelease(["--configuration=release"]))
    #expect(!isRelease(["-c", "debug", "--product", "release-tools"]))
    #expect(!isRelease([]))
}

/// R8 renames classes; Swift finds Java classes by name and Java finds Swift by native method names.
@Test func theAARCarriesRulesThatKeepNativeMethodsAndSwanClasses() {
    let rules = consumerProguardRules(package: nil)
    #expect(rules.contains("-keepclasseswithmembernames class * { native <methods>; }"))
    #expect(rules.contains("-keep class swan.** { *; }"))
    #expect(consumerProguardRules(package: "-keep class my.Callback { *; }").contains("-keep class my.Callback { *; }"))
}

/// The app had to know that libc++_shared.so loads before the library; a generated loader knows it.
@Test func theLoaderLoadsLibcxxBeforeTheLibrary() throws {
    let loader = loaderSource(package: "swift.cisumbridge", product: "CisumBridge")
    #expect(loader.name == "CisumBridgeLoader")
    let source = loader.source
    #expect(source.contains("package swift.cisumbridge;"))
    let libcxx = try #require(source.range(of: "loadLibrary(\"c++_shared\")"))
    let library = try #require(source.range(of: "loadLibrary(\"CisumBridge\")"))
    #expect(libcxx.lowerBound < library.lowerBound)
    #expect(loaderSource(package: "a", product: "My-Lib 2").name == "MyLib2Loader")
}

@Test func theLoaderLivesInTheManifestsPackage() {
    #expect(manifestPackage("<manifest xmlns:android=\"x\" package=\"com.example.lib\">") == "com.example.lib")
    #expect(manifestPackage("<manifest package=\"a.b\"\n  xmlns:android=\"x\">") == "a.b")
    #expect(manifestPackage("<application/>") == nil)
}

@Test func symbolsSitBesideTheArchive() {
    #expect(symbolsDirectory(forArchive: "dist/Net.aar") == "dist/Net.symbols")
}

// MARK: - setup

/// The SDK archive downloads while the toolchain installs, but only when that is a win and nobody is
/// about to be asked a question (a 1 GB download before "install it? n" would be rude).
@Test func theSDKDownloadsInTheBackgroundOnlyWhenItHelps() {
    func should(check: Bool = false, quiet: Bool = true, toolchainOK: Bool = false, sdkOK: Bool = false, checksum: Bool = true) -> Bool {
        shouldPredownloadSDK(check: check, nonInteractive: quiet, toolchainMatches: toolchainOK, sdkInstalled: sdkOK, hasChecksum: checksum)
    }
    #expect(should())
    #expect(!should(check: true))  // --check changes nothing
    #expect(!should(quiet: false))  // it would ask first
    #expect(!should(toolchainOK: true))  // nothing to overlap with
    #expect(!should(sdkOK: true))
    #expect(!should(checksum: false))  // an unverified download is not trusted
}

@Test func theBackgroundSDKArchiveNameIsOneSwiftRecognises() throws {
    let pins = try resolvePins(swift: nil, config: [:])
    #expect(sdkDownloadPath(pins).hasSuffix("swift-6.4.2-RELEASE_android.artifactbundle.tar.gz"))
}

/// install.sh in CI ran four `swift` health checks that `setup` runs again, 12 to 39 s on a runner.
@Test func installShSkipsItsChecksInCI() throws {
    let install = try repoFile("install.sh")
    #expect(install.contains("${CI:-}"))
    #expect(install.contains("exit 0"))
}
