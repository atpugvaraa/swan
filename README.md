<p align="center">
  <img src="docs/swan-logo.svg" alt="Swan" width="260">
</p>

<h1 align="center">Swan</h1>

<p align="center">
  <b>Build, run and package Swift for Android from one CLI, and write Swift classes that extend Java classes.</b><br>
  <code>swift android build · run · aar · setup</code>
</p>

<p align="center">
  <a href="https://github.com/atpugvaraa/swan/actions/workflows/ci.yml"><img src="https://github.com/atpugvaraa/swan/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/atpugvaraa/swan/releases/latest"><img src="https://img.shields.io/github/v/release/atpugvaraa/swan" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/atpugvaraa/swan" alt="MIT"></a>
</p>

<p align="center">
  <img src="docs/img/demo.gif" alt="An Android Activity written in Swift: a counter that keeps its value when the app is left and reopened" width="260"><br>
  <sub>An Activity written in Swift. The counters live in a Swift object and survive leaving the app.</sub>
</p>

## Swift extends Java

```swift
import AndroidKit

final class MainActivity: Activity {
    var taps = 0

    override func onCreate(_ state: Bundle?) {
        super.onCreate(state)
        let button = Button(self)
        button.setText("Tap")
        button.onClick { [unowned self] _ in taps += 1 }
        setContentView(button)
    }
}
```

No Java, no Kotlin, no Gradle project. `swift android run HelloActivity` builds the APK, installs it and launches it.

A JVM only runs an override that exists in a Java class, so a build plugin writes one:

```mermaid
flowchart LR
    S["<b>MainActivity: Activity</b><br/>Swift"] -- "SwiftAndroidPlugin<br/>generates" --> J["<b>MainActivity.java</b><br/>extends Activity<br/>native onCreate(…)"]
    J -- "JNI" --> O["<b>your override</b><br/>Swift"]
```

## Install

```bash
curl -fsSL https://github.com/atpugvaraa/swan/releases/latest/download/install.sh | bash
```

or `brew install atpugvaraa/atpugvaraa/swan`. macOS 15+ (universal) and Linux x86_64.

## Quickstart

```bash
swift android setup                     # toolchain, Swift SDK for Android, NDK: checked, installed if missing
swift android build --product MyLib     # cross-compile
swift android aar MyLib -c release      # MyLib.aar, for a Gradle app
```

`setup --check` only reports. [How it works](docs/HOW-IT-WORKS.md) · [Every command, by hand](docs/BY-HAND.md)

## What you get

| | |
|---|---|
| `swift android setup` | A machine that can build for Android: pinned toolchain, SDK and NDK, linked. |
| `swift android build` | `swift build` with the right SDK and triple. |
| `swift android run` | Build, package an APK (no Gradle), install, launch. Executables run from the shell. |
| `swift android aar` | A Gradle-ready `.aar`: static runtime, loader class, R8 rules, symbols. |
| `swift android wrap` | Swift wrappers for Android's classes. |
| `swift jvm wrap` | Swift wrappers for any other Java class, from your own jars. |
| `swift jvm run` | Swift inside a Java program on your computer: build, pack the generated Java, start it (no Gradle). |
| `swift jvm jar` | The same, stopping at the jar. |
| `SwiftAndroidPlugin` | A Swift class that inherits a Java class becomes a real Java subclass. |
| `AnyJavaObject.implemented(by:)` | A Swift closure as a Java interface. |

Built on [swift-java](https://github.com/swiftlang/swift-java) and the Swift SDK for Android.

## Examples

| | |
|---|---|
| [HelloJNI](Examples/HelloJNI) | A Java Activity calling one Swift function. |
| [HelloActivity](Examples/HelloActivity) | The Activity above, with a button, in pure Swift. |
| [HelloExtract](Examples/HelloExtract) | Java calling a typed Swift API (swift-java's jextract). |

## Bonus: Swift inside Minecraft

<p align="center">
  <img src="docs/img/minecraft-screen.png" alt="A Minecraft 26.2 screen with a button labelled Press me (Swift)" width="620">
</p>

That screen is a Swift class. The same plugin that turns `MainActivity` into a Java subclass works on a
desktop JVM: this one subclasses Minecraft's `Screen` inside a Fabric mod. It overrides `init()`, `tick()`
and `onClose()`, keeps its state in Swift properties, and the button's click handler is a Swift closure.

<details>
<summary><code>AsmScreen.swift</code></summary>

```swift
import FabricKit
import Swan
import SwiftJava

/// A Minecraft screen written in Swift. Minecraft calls `init()` when the screen opens or the
/// window resizes, and `tick()` twenty times a second; both land in the overrides below.
final class AsmScreen: MinecraftScreen {
    var ticks = 0
    var presses = 0
    var onPress: MinecraftButtonOnPress?
    var button: MinecraftButton?

    override func `init`() {
        super.`init`()
        print("[ASM-SWIFT] AsmScreen.init, \(width)x\(height), title: \(getTitle()?.getString() ?? "nil")")

        let env = javaEnvironment
        // A Swift closure standing in for the Java interface Button.OnPress.
        let onPress = MinecraftButtonOnPress.implemented(environment: env) { [unowned self] _, _ in
            presses += 1
            print("[ASM-SWIFT] button pressed \(presses)× after \(ticks) ticks")
            return nil
        }
        let label = try! JavaClass<MinecraftComponent>(environment: env).literal("Press me (Swift)")?.as(MinecraftComponent.self)
        let button = try! JavaClass<MinecraftButton>(environment: env).builder(label, onPress)?
            .bounds(width / 2 - 100, height / 2 - 10, 200, 20)?
            .build()
        _ = addRenderableWidget(button?.as(MinecraftGuiEventListener.self))
        self.onPress = onPress
        self.button = button
    }

    override func tick() {
        super.tick()
        ticks += 1
        if ticks % 20 == 0 { print("[ASM-SWIFT] AsmScreen.tick \(ticks)") }
    }

    override func onClose() {
        print("[ASM-SWIFT] AsmScreen.onClose after \(ticks) ticks and \(presses) presses")
        super.onClose()
    }
}
```

</details>

The mod is not published yet.

## Limits

Swan is v0.x.

- The API is Java's, written in Swift: there is no SwiftUI or Compose layer.
- Overrides are found with regular expressions, so closure or tuple parameters are not understood.
- Protected constructors and generic methods are left out of swift-java's wrappers and are declared by hand.
- A Swift object made for a Java object is never freed.
- An `.aar` holds one architecture.

All of them, with the reasons: [docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md#limits-in-full).

MIT
