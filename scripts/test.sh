set -o pipefail
source scripts/env.sh
mkdir -p .rr
echo "--- swift test (core)"
( cd Packages/RecruiterRadarCore && perl -e "alarm shift; exec @ARGV" 300 swift test --no-parallel > ../../.rr/swifttest.log 2>&1 ); STATUS=$?
grep -E "error:|✘|Test run with|Expectation failed|recorded an issue" .rr/swifttest.log | grep -v "^Failed frontend" | cut -c1-400 | head -120
echo "swift test exit=$STATUS"
if [ $STATUS -ne 0 ]; then
  CR=$(ls -t ~/Library/Logs/DiagnosticReports/RecruiterRadarCoreTests* ~/Library/Logs/DiagnosticReports/swiftpm-testing-helper* 2>/dev/null | head -1)
  if [ -n "$CR" ] && [ $(( $(date +%s) - $(stat -f %m "$CR") )) -lt 600 ]; then
    echo "--- crash report $CR"; grep -E '"symbol"|exception|"type"' "$CR" | head -40
    grep -A25 "Crashed:" "$CR" | head -30
  fi
fi
echo "--- xcodebuild"
xcodebuild -project RecruiterRadar.xcodeproj -scheme RecruiterRadar -configuration Debug \
  -derivedDataPath .build/DerivedData -destination 'platform=macOS' \
  -allowProvisioningUpdates build > .rr/xcodebuild.log 2>&1; XSTATUS=$?
grep -E "error:|warning: .*\.swift|BUILD (SUCCEEDED|FAILED)" .rr/xcodebuild.log | sort -u | cut -c1-400 | head -80
echo "xcodebuild exit=$XSTATUS"
