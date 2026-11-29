cask "easyright" do
  version "0.1.2"
  sha256 "e9287849158e7bf333a19b01ddca230043a79c9a15bc0c938149f39b13c4fc3a"

  url "https://github.com/light-cheng/EasyRight/releases/download/v#{version}/EasyRight-v#{version}-macOS-Universal.dmg"
  name "EasyRight"
  desc "Finder right-click context menu assistant"
  homepage "https://github.com/light-cheng/EasyRight"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :ventura

  app "EasyRight.app"

  uninstall_postflight do
    system_command "/usr/bin/osascript",
                   args: ["-l", "JavaScript", "-e", 'ObjC.import("AppKit"); $.NSUpdateDynamicServices();']
  end

  uninstall quit:  "com.easyright.app",
            trash: "~/Library/Services/EasyRightQuickActions.service"

  zap trash: [
    "~/Library/Application Support/EasyRight",
    "~/Library/Containers/com.easyright.app",
    "~/Library/Containers/com.easyright.app.extension",
    "~/Library/Group Containers/group.com.easyright.app",
    "~/Library/Preferences/com.easyright.app.plist",
    "~/Library/Services/EasyRightQuickActions.service",
  ]

  caveats <<~EOS
    EasyRight is an Ad-hoc signed, not notarized community build.
    First try Control-click > Open, or System Settings > Privacy & Security
    > Open Anyway. If macOS still blocks this verified download, remove the
    quarantine attribute from this app only, then open it:

      sudo /usr/bin/xattr -dr com.apple.quarantine "/Applications/EasyRight.app"
      open "/Applications/EasyRight.app"

    Enter your macOS administrator password when prompted; Terminal does not
    display password characters. Do not disable Gatekeeper globally.

    If an upgrade from version 1.2.0 fails with
    "pluginkit -r com.easyright.app.extension", it is using an
    uninstall script saved by that old Cask. Run this one-time recovery:

      rm -rf "$(brew --caskroom)/easyright"
      brew install --cask --force light-cheng/easyright/easyright

    This clears only the stale Homebrew receipt. App settings are preserved.
  EOS
end
