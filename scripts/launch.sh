set -o pipefail
source scripts/env.sh
bash scripts/test.sh
APP=".build/DerivedData/Build/Products/Debug/Recruiter Radar.app"
echo "--- signature"; codesign -dv --entitlements - "$APP" 2>&1 | grep -E "Signature|Identifier|app-sandbox|network" | head
pkill -x "Recruiter Radar" 2>/dev/null; sleep 1
open "$APP" && echo launched
