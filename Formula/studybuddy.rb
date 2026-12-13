class Studybuddy < Formula
  desc "Desktop Chihuahua companion for focus sessions and shared classrooms"
  homepage "https://github.com/njzneverdie/StudyBuddy-Community"
  url "https://github.com/njzneverdie/StudyBuddy-Community/archive/77544bc8ee96c3e62395b33affc5127383b93c30.tar.gz"
  version "2.24.0"
  sha256 "486c4d8ac08fe3f35971e134d651175a3988395731534f6ab41ccc6d813fe3c0"
  license "MIT"

  depends_on xcode: ["16.0", :build]
  depends_on macos: :sonoma

  def install
    # Homebrew already sandboxes the build. Swift macro plug-ins cannot nest a second sandbox.
    xcodebuild "-quiet", "-project", "StudyBuddy.xcodeproj",
           "-scheme", "StudyBuddy", "-configuration", "Release",
           "-destination", "generic/platform=macOS", "-derivedDataPath", buildpath/"Derived",
           "ARCHS=#{Hardware::CPU.arch}", "ONLY_ACTIVE_ARCH=NO", "CODE_SIGN_IDENTITY=-",
           "DEVELOPMENT_TEAM=", "CODE_SIGN_STYLE=Manual", "GCC_GENERATE_DEBUGGING_SYMBOLS=NO",
           "SWIFT_SERIALIZE_DEBUGGING_OPTIONS=NO", "ENABLE_DEBUG_DYLIB=NO",
           "OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox", "build"
    prefix.install "Derived/Build/Products/Release/StudyBuddy.app"
    (bin/"studybuddy").write <<~SH
      #!/bin/sh
      exec /usr/bin/open "#{opt_prefix}/StudyBuddy.app"
    SH
  end

  test do
    app = prefix/"StudyBuddy.app"
    helper = app/"Contents/Helpers/StudyBuddyUSBReceiver"
    manifest = app/"Contents/Resources/USBRelay/relay-manifest.json"
    assert_path_exists helper
    assert_equal JSON.parse(manifest.read).fetch("binarySHA256"), helper.sha256
    system "/usr/bin/codesign", "--verify", "--deep", "--strict", app
    assert_equal version.to_s, shell_output("/usr/bin/plutil -extract CFBundleShortVersionString raw '#{app}/Contents/Info.plist'").strip
  end
end
