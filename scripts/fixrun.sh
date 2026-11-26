echo "--- stopping stuck runs"
pkill -f "scripts/launch.sh" && echo "killed old launch.sh"
pkill -f "RecruiterRadarCorePackageTests" && echo "killed hung test runner"
pkill -f "swiftpm-testing-helper" && echo "killed testing helper"
pkill -f "swift-test" ; sleep 2
bash scripts/launch.sh
