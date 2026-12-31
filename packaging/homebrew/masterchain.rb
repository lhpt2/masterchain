# Homebrew cask for MasterChain, for the tap lhpt2/homebrew-tap (copy it to Casks/masterchain.rb
# there). Tools/update-cask.sh sets version and sha256 after `make dist` for a release.
cask "masterchain" do
  version "8.5.1"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/lhpt2/masterchain/releases/download/v#{version}/MasterChain-#{version}.dmg"
  name "MasterChain"
  desc "Play the Mac's audio on several outputs of an audio interface, with mixes and effects"
  homepage "https://github.com/lhpt2/masterchain"

  livecheck do
    url :url
    strategy :github_latest
  end

  # Sonoma or later (it needs 14.2: the process tap APIs it records the system's audio with)
  depends_on macos: :sonoma

  app "MasterChain.app"
  binary "#{appdir}/MasterChain.app/Contents/Resources/masterchain"

  uninstall quit:       "de.masterchain.app",
            login_item: "MasterChain"

  zap trash: [
    "~/Library/Application Support/MasterChain",
    "~/Library/Caches/de.masterchain.app",
    "~/Library/HTTPStorages/de.masterchain.app",
    "~/Library/Preferences/de.masterchain.app.plist",
    "~/Library/Saved Application State/de.masterchain.app.savedState",
  ]

  caveats <<~EOS
    MasterChain is not notarized by Apple: the first time, macOS refuses to open it.
    Open it once with System Settings > Privacy & Security > "Open Anyway", or run:
      xattr -dr com.apple.quarantine "#{appdir}/MasterChain.app"

    It needs macOS 14.2 or later, and asks for the "System Audio Recording" permission.
  EOS
end
