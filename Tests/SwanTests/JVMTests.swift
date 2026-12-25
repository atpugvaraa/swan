import Foundation
import Testing
@testable import swift_android

@Test func settingsComeFromTheJVMSectionAndTyposAreErrors() throws {
    #expect(try JVMSettings([:]).classpath.isEmpty)
    let settings = try JVMSettings(["swift": "6.4.2", "jvm": ["main": "app.Main", "release": 21, "classpath": ["a.jar"]]])
    #expect(settings.main == "app.Main")
    #expect(settings.release == 21)
    #expect(settings.classpath == ["a.jar"])
    #expect(throws: Failure.self) { try JVMSettings(["jvm": ["mian": "app.Main"]]) }
    #expect(throws: Failure.self) { try JVMSettings(["jvm": ["classpath": "a.jar"]]) }
}

@Test func variablesExpandAndUnknownOnesAreErrors() throws {
    #expect(try expand("-Dmods=${jar}:${HOME}/b.jar", ["jar": "/x.jar", "HOME": "/me"]) == "-Dmods=/x.jar:/me/b.jar")
    #expect(throws: Failure.self) { try expand("${NOPE}/a", [:]) }
}

@Test func aTextFileOnTheClasspathListsJars() throws {
    let directory = NSTemporaryDirectory() + "swan-classpath-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }
    for jar in ["a.jar", "b.jar", "c.jar"] { try "".write(toFile: "\(directory)/\(jar)", atomically: true, encoding: .utf8) }
    try "${d}/a.jar:${d}/b.jar\n${d}/c.jar\n".write(toFile: "\(directory)/list.txt", atomically: true, encoding: .utf8)
    #expect(try classpathEntries(["${d}/list.txt"], ["d": directory]) == ["a", "b", "c"].map { "\(directory)/\($0).jar" })
    #expect(throws: Failure.self) { try classpathEntries(["${d}/missing.jar"], ["d": directory]) }
}

@Test func theJavaCommandPutsOptionsBeforeTheClassAndArgumentsAfter() throws {
    let settings = try JVMSettings(["jvm": ["main": "app.Main", "options": ["-Dmods=${jar}"], "arguments": ["--a"]]])
    let command = try javaCommand(java: "java", settings: settings, jar: "/p.jar", libraries: "/lib", classpath: ["/x.jar"],
                                  extra: ["typed"], variables: ["jar": "/p.jar"])
    #expect(command == ["java", "--enable-native-access=ALL-UNNAMED", "-Djava.library.path=/lib", "-Dmods=/p.jar",
                        "-cp", "/p.jar:/x.jar", "app.Main", "--a", "typed"])
}

/// Minecraft's Player.java has a nested record. The plugin took its wrapper for a Swift subclass and
/// generated code that did not compile.
@Test func wrappedRecordsAreNotSwiftSubclasses() {
    let source = """
        @JavaRecord("net.minecraft.world.entity.LivingEntity$Fallsounds")
          open class Fallsounds: JavaObject {
          }
        """
    let wrappers = javaWrappers(in: source).merging(["JavaObject": "java.lang.Object"]) { first, _ in first }
    #expect(javaSubclasses(in: source, wrappers: wrappers).isEmpty)
}

/// Wrapping BlockPos failed with "method does not override any method from its superclass".
@Test func methodsTheCompilerAddedAreLeftOutOfWrappers() {
    let bridges = bridgeSignatures(in: """
          this_class: #7                          // pkg/Pos$Mutable
          public pkg.Vec at(int, long);
            flags: (0x1041) ACC_PUBLIC, ACC_BRIDGE, ACC_SYNTHETIC
          public pkg.Pos at(int);
            flags: (0x0001) ACC_PUBLIC
        """)
    #expect(bridges == ["public pkg.Vec pkg.Pos$Mutable.at(int,long)"])
    func method(_ signature: String, _ declaration: String) -> String {
        "    /// Java method `at`.\n    ///\n    /// ```java\n    /// \(signature)\n    /// ```\n  @JavaMethod\n  \(declaration)\n"
    }
    let real = method("public pkg.Pos pkg.Pos$Mutable.at(int)", "open func at(_ a: Int32) -> Pos!")
    let bridge = method("public pkg.Vec pkg.Pos$Mutable.at(int,long)", "open override func at(_ a: Int32, _ b: Int64) -> Vec!")
    #expect(removingMethods(bridges, from: real + bridge + "}") == real + "}")
}

/// Wrapping Vec3 failed with "invalid redeclaration of 'x()'": Java lets a field and a method share a name.
@Test func aMethodNamedLikeAFieldIsLeftOutOfWrappers() {
    let source = """
        open class Vec3: JavaObject {
          @JavaField(isFinal: true)
          public var x: Double

            /// Java method `x`.
            ///
            /// public double net.minecraft.world.phys.Vec3.x()
          @JavaMethod
          open func x() -> Double

            /// Java method `x`.
            ///
            /// public double net.minecraft.world.phys.Vec3.x(double)
          @JavaMethod
          open func x(_ scale: Double) -> Double
        }
        extension JavaClass<Vec3> {
            /// Java method `x`.
            ///
            /// public static double net.minecraft.world.phys.Vec3.x()
          @JavaStaticMethod
          public func x() -> Double
        }
        """
    let wrapped = removingMethods([], from: source)
    #expect(wrapped.contains("public var x: Double"))
    #expect(!wrapped.contains("open func x() -> Double"))
    #expect(wrapped.contains("open func x(_ scale: Double)"))
    #expect(wrapped.contains("public func x() -> Double"))
}
