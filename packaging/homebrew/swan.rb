# Template for Formula/swan.rb in atpugvaraa/homebrew-atpugvaraa.
# The release workflow fills in @VERSION@, @MACOS_SHA@ and @LINUX_SHA@ and pushes it there.
class Swan < Formula
  desc "swift android: build, package and run Swift for Android"
  homepage "https://github.com/atpugvaraa/swan"
  version "@VERSION@"
  license "MIT"

  on_macos do
    url "https://github.com/atpugvaraa/swan/releases/download/v@VERSION@/swan-macos-universal.tar.gz"
    sha256 "@MACOS_SHA@"
  end

  on_linux do
    on_intel do
      url "https://github.com/atpugvaraa/swan/releases/download/v@VERSION@/swan-linux-x86_64.tar.gz"
      sha256 "@LINUX_SHA@"
    end
  end

  def install
    bin.install "swift-android"
  end

  def caveats
    <<~EOS
      Link it into your Swift toolchain so that `swift android` and `swift jvm` work:
        swift-android install
      That needs a swift.org toolchain (swiftly) and the Swift SDK for Android.
    EOS
  end

  test do
    assert_match "USAGE: swift android", shell_output("#{bin}/swift-android")
  end
end
