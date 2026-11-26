sw_vers; uname -m
xcode-select -p
xcodebuild -version
swift --version
which xcodegen brew git
xcrun simctl help >/dev/null 2>&1 && echo simctl-ok
security find-identity -v -p codesigning | head -5
ls ~/Library/MobileDevice/Provisioning\ Profiles 2>/dev/null | head -3
defaults read com.apple.dt.Xcode IDEProvisioningTeams 2>/dev/null | head -20
