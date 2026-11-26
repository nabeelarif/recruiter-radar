# Use full Xcode without changing the system-wide xcode-select setting.
if [ -z "$DEVELOPER_DIR" ]; then
  for x in /Applications/Xcode.app /Applications/Xcode-beta.app $(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null); do
    if [ -d "$x/Contents/Developer" ]; then export DEVELOPER_DIR="$x/Contents/Developer"; break; fi
  done
fi
echo "DEVELOPER_DIR=$DEVELOPER_DIR"
