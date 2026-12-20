import Testing
@testable import swift_android

@Test func runSplitsBuildOptionsProductAndProgramArguments() throws {
    let invocation = try Invocation(
        ["--arch", "x86_64", "-c", "release", "--static-swift-stdlib", "probe", "search", "--api", "-c"],
        takesProduct: true
    )
    #expect(invocation.arch == "x86_64")
    #expect(invocation.api == "28")
    #expect(invocation.buildArguments == ["-c", "release", "--static-swift-stdlib"])
    #expect(invocation.product == "probe")
    // After the product, even words that look like our options belong to the program.
    #expect(invocation.programArguments == ["search", "--api", "-c"])
}

@Test func buildPassesBareWordsThrough() throws {
    let invocation = try Invocation(["--api", "31", "--product", "CisumBridge"], takesProduct: false)
    #expect(invocation.api == "31")
    #expect(invocation.product == nil)
    #expect(invocation.buildArguments == ["--product", "CisumBridge"])
}

@Test func missingValueFails() {
    #expect(throws: Failure.self) { try Invocation(["--arch"], takesProduct: false) }
}

@Test func findsFinalOverridesInEitherOrder() {
    for modifiers in ["override final", "final override"] {
        let source = "class A: Screen { \(modifiers) func render() {} }"
        let found = javaSubclasses(in: source, wrappers: ["Screen": "example.Screen"])
        #expect(found.first?.methods.map(\.name) == ["render"], "\(modifiers)")
    }
}

@Test func findsSwiftSubclassesOfJavaClasses() throws {
    let wrappers = javaWrappers(in: """
        @JavaClass("android.app.Activity")
        open class Activity: Context {}
        @JavaClass("android.os.Bundle") open class Bundle: JavaObject {}
        """)
    #expect(wrappers == ["Activity": "android.app.Activity", "Bundle": "android.os.Bundle"])

    let found = javaSubclasses(in: """
        final class MainActivity: Activity {
            var taps = 0
            override func onCreate(_ state: Bundle?) {
                super.onCreate(state)
                if taps > 0 { taps = 0 }
            }
            override func onKeyDown(_ code: Int32, _ event: Bundle?) -> Bool { true }
            func helper() {}
        }
        class Plain: Other { override func f() {} }
        """, wrappers: wrappers)
    #expect(found == [
        JavaSubclass(name: "MainActivity", superclass: "Activity", methods: [
            .init(name: "onCreate", parameters: ["Bundle?"], result: nil),
            .init(name: "onKeyDown", parameters: ["Int32", "Bundle?"], result: "Bool"),
        ])
    ])

    let java = try javaStub(found[0], package: "app", library: "App", wrappers: wrappers)
    #expect(java.contains("public class MainActivity extends android.app.Activity"))
    #expect(java.contains("public boolean onKeyDown(int a0, android.os.Bundle a1)"))
    #expect(java.contains("if (swanIn1) { return super.onKeyDown(a0, a1); }"))
    #expect(try swiftThunks(found, package: "my_app").contains(#"@_cdecl("Java_my_1app_MainActivity_swan0")"#))
}

@Test func repeatsTheSuperclassConstructors() throws {
    let wrapperSource = """
        @JavaClass("net.minecraft.Screen")
        open class Screen: JavaObject {
          @JavaMethod
          @_nonoverride public convenience init(_ title: Component?, _ depth: Int32, environment: JNIEnvironment? = nil)
          @JavaMethod open func tick()
        }
        @JavaInterface("net.minecraft.Component") public struct Component {}
        """
    #expect(wrapperConstructors(in: wrapperSource) == ["Screen": [["Component?", "Int32"]]])
    let wrappers = javaWrappers(in: wrapperSource)
    var mine = javaSubclasses(in: "final class Mine: Screen { override func tick() {} }", wrappers: wrappers)[0]
    mine.constructors = [["Component?", "Int32"]]
    #expect(try javaStub(mine, package: "mod", library: "Mod", wrappers: wrappers)
        .contains("public Mine(net.minecraft.Component a0, int a1) { super(a0, a1); }"))
    let swift = try swiftThunks([mine], package: "mod", wrappers: wrappers)
    #expect(swift.contains(#"SwanPeer.new("mod.Mine", "(Lnet/minecraft/Component;I)V", arguments, env)"#))
}

@Test func setupPinsTheToolchainSDKAndNDKTogether() throws {
    let pins = try resolvePins(swift: nil, config: [:])
    #expect(pins.swift == "6.4.2")
    #expect(pins.sdkName == "swift-6.4.2-RELEASE_android")
    #expect(pins.ndk == "30.0.16248370")
    #expect(pins.sdkChecksum?.count == 64)

    // swan.json overrides one value without losing the rest.
    #expect(try resolvePins(swift: nil, config: ["ndk": "29.0.1"]).ndk == "29.0.1")
    // A version swan does not know needs its NDK spelled out; the SDK URL follows swift.org's pattern.
    #expect(throws: Failure.self) { try resolvePins(swift: "6.9.9", config: [:]) }
    let unknown = try resolvePins(swift: "6.9.9", config: ["ndk": "31.0"])
    #expect(unknown.sdkURL.hasSuffix("swift-6.9.9-RELEASE/swift-6.9.9-RELEASE_android.artifactbundle.tar.gz"))
    #expect(unknown.sdkChecksum == nil)
}

@Test func setupOptionsAndJavaVersions() throws {
    let options = try SetupOptions(["--check", "--yes", "--swift", "6.4.2", "--use"])
    #expect(options.check && options.yes && options.use && options.swift == "6.4.2")
    #expect(throws: Failure.self) { try SetupOptions(["--bogus"]) }
    #expect(javaMajor("javac 27.0.1.0.3") == 27)
    #expect(javaMajor("javac 17.0.21") == 17)
    #expect(javaMajor("javac 1.8.0_402") == 8)
    #expect(javaMajor("not java") == nil)
}
