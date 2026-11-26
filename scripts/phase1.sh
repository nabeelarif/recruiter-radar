set -o pipefail
source scripts/env.sh
echo "--- toolchain"; sw_vers -productVersion; xcodebuild -version; swift --version 2>&1 | head -1; which xcodegen brew
echo "--- signing identities"; security find-identity -v -p codesigning | head -5
echo "--- swift test (core)"
( cd Packages/RecruiterRadarCore && swift test 2>&1 | tail -80 ); echo "swift test exit=$?"
echo "--- xcodebuild"
xcodebuild -project RecruiterRadar.xcodeproj -scheme RecruiterRadar -configuration Debug \
  -derivedDataPath .build/DerivedData -destination 'platform=macOS' \
  -allowProvisioningUpdates build 2>&1 \
  | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)|\*\*" | grep -v "^ld: warning" | head -80
echo "xcodebuild exit=${PIPESTATUS[0]}"
