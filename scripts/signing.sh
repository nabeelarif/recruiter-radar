source scripts/env.sh
echo "--- identities"; security find-identity -v -p codesigning
echo "--- teams (Xcode prefs)"; defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | head -30
defaults read com.apple.dt.Xcode IDEProvisioningTeams 2>/dev/null | head -30
