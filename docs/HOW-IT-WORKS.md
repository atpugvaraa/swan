# How Swan works

The details behind the [README](../README.md). Every command a verb runs is in [BY-HAND.md](BY-HAND.md).

## `swift android aar`

Packages a dynamic library product as `<product>.aar` for a Gradle app (`implementation(files("libs/<product>.aar"))`).

- Links the static Swift standard library by default (`--dynamic-stdlib` packs the runtime instead),
  with the OpenSSL and zlib that `URLSession` needs. Without them a library using `URLSession` is left
  with about 140 undefined symbols and fails when Android loads it.
- Adds a loader class, `<package>.<Product>Loader.load()`, that loads `libc++_shared.so` and then the library.
- Adds a `proguard.txt` that keeps native methods and `swan.**`, followed by the package's own
  `Android/proguard.txt` if it has one.
- `-c release` strips the libraries and keeps the unstripped ones in `<product>.symbols/<abi>/`.
- `--output` takes a `.aar` file or a directory, `--install-to DIR` also copies it there (a Gradle app's
  `libs`). stdout is only the path; the build's own output goes to stderr.

## Apps

A package whose product is a dynamic library, with an `Android/` directory beside `Package.swift`:

```
Android/AndroidManifest.xml   required
Android/java/                 optional Java sources
Android/res/                  optional resources
```

`run` compiles Java with `javac` and `d8`, links the manifest with `aapt2`, adds the Swift libraries,
signs with the debug keystore, and uses `adb` to install and launch.

## Subclassing Java classes in Swift

Add the plugin to the target:

```swift
.target(
    name: "HelloActivity",
    dependencies: [.product(name: "AndroidKit", package: "swan")],
    swiftSettings: [.swiftLanguageMode(.v5)],
    plugins: [.plugin(name: "SwiftAndroidPlugin", package: "swan")]
)
```

A JVM only runs an override that exists in a Java class. For each Swift class that inherits from a
`@JavaClass` wrapper, the plugin writes a Java subclass whose overrides call into Swift, and the JNI
entry points for them. The Java class is named `<module, lowercased>.<Swift class>`; that is the
name the manifest uses. The Java object keeps its Swift object alive, so stored properties persist.

A Swift closure becomes a Java interface with `SomeInterface.implemented { method, arguments in … }`.

## Calling Swift from Java

Add swift-java's `JExtractSwiftPlugin` and a `swift-java.config` to a target, and its public Swift
API becomes Java classes. `swift android run` compiles those bindings, and the SwiftKit classes
they need, straight into the APK: nothing is published to Maven and there is no Gradle plugin.
See [Examples/HelloExtract](Examples/HelloExtract).

## Wrapping Java classes

```bash
swift android wrap AndroidKit android.widget.Toast android.net.Uri
swift jvm wrap MyTarget --cp gson.jar com.google.gson.Gson      # any other Java
```

## `swift jvm`: Java that is not Android

`swift jvm run <product>` builds a dynamic library for this computer, compiles the Java that
`SwiftAndroidPlugin` generated (and `JVM/java`), packs it with `JVM/resources` into a jar, and starts a Java
program with the jar, the classpath and the Swift library in place. `swift jvm jar` stops at the jar, which
does not contain the Swift library. What is particular to the program goes in the package's `swan.json`:

```json
{
  "jvm": {
    "home": "${HOME}/jdk-21",
    "release": 21,
    "classpath": ["libs/gson.jar", "more-jars.txt"],
    "main": "com.example.Main",
    "options": ["-Xmx2G"],
    "arguments": ["--verbose"]
  }
}
```

Only `main` is required, and only by `run`. A `.txt` entry lists more jars, separated by `:` or newlines.
`${jar}` is the built jar, `${package}` the package's directory, and other names come from the environment.
Jars inside a jar are unpacked for `wrap` and for compiling. `swift jvm wrap` uses the same classpath.

## Not only Android

The generator and the `Swan` library have no Android in them. A Fabric mod uses the same plugin for
a Swift subclass of Minecraft's `Screen`. `swift jvm run` can start one; a Gradle project can instead compile
the generated Java from `.build/plugins/outputs/<package>/<target>/destination/SwiftAndroidPlugin/swan-java`.

## Limits, in full

- Overrides are found with regular expressions: parameters that are closures, tuples or
  two-argument generics are not understood.
- A Swift subclass repeats the constructors its wrapper declares. swift-java 0.7.0 does not wrap
  protected constructors or generic methods, so those are declared by hand (see FabricKit).
- Abstract Java methods cannot be overridden yet (the generated Java calls `super`).
- A Swift object made for a Java object is never freed.
- The APK carries the whole Swift runtime uncompressed (about 125 MB) and one architecture.
- `print` goes nowhere in an app; there is no logcat bridge yet.
- Kotlin sources are not compiled (Java only): there is no `kotlinc` step.
- No AndroidManifest generation for apps, no release signing. An `.aar` holds one architecture.
