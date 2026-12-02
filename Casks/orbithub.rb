# OrbitHub Homebrew Cask Template
# Licensed under GNU General Public License v3.0 or later (GPL-3.0-or-later).
#
# Usage options:
#   1. Direct repository tap:
#        brew tap YOUR_GITHUB_USERNAME/orbithub https://github.com/YOUR_GITHUB_USERNAME/OrbitHub
#        brew install --cask orbithub
#        (On Homebrew 4.x/5.x you may also pass `--no-quarantine`.)
#   2. Dedicated `homebrew-tap` repository:
#        Copy the rendered `build/orbithub.rb` (or release asset `orbithub.rb`, which has `version`
#        and `sha256` filled in automatically) to `Casks/orbithub.rb` in `homebrew-tap`.

cask "orbithub" do
  version "0.1.0"
  sha256 :no_check

  url "https://github.com/YOUR_GITHUB_USERNAME/OrbitHub/releases/download/v#{version}/OrbitHub.dmg"
  name "OrbitHub"
  desc "Native gesture-driven radial launcher built for muscle memory"
  homepage "https://github.com/YOUR_GITHUB_USERNAME/OrbitHub"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: (respond_to?(:postflight_steps) ? :sonoma : ">= :sonoma")

  app "OrbitHub.app"

  # Community builds are ad-hoc signed by default; clear Gatekeeper quarantine after staging
  # across both Homebrew 7+ (`postflight_steps`) and Homebrew 4/5 (`postflight`).
  if respond_to?(:postflight_steps)
    postflight_steps do
      run "/usr/bin/xattr",
          args:           ["-dr", "com.apple.quarantine", "{{appdir}}/OrbitHub.app"],
          writable_paths: ["OrbitHub.app"],
          writable_base:  :appdir,
          must_succeed:   false
    end
  else
    postflight do
      system_command "/usr/bin/xattr",
                     args:         ["-dr", "com.apple.quarantine", "#{appdir}/OrbitHub.app"],
                     must_succeed: false
    end
  end

  uninstall quit: "org.orbithub.OrbitHub"

  zap trash: [
    "~/Library/Application Support/OrbitHub",
    "~/Library/Caches/org.orbithub.OrbitHub",
    "~/Library/HTTPStorages/org.orbithub.OrbitHub",
    "~/Library/Preferences/org.orbithub.OrbitHub.plist",
    "~/Library/Saved Application State/org.orbithub.OrbitHub.savedState",
  ]

  caveats <<~EOS
    OrbitHub requires Accessibility permission to listen for global modifier gestures and shortcuts:
      System Settings -> Privacy & Security -> Accessibility
  EOS
end
