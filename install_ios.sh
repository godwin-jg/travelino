#!/usr/bin/env bash
# Install Travelino on connected iPhone and show trust steps.
# Usage: ./install_ios.sh
#        ./install_ios.sh 00008130-00126586368B803A   (optional device id)

set -e
cd "$(dirname "$0")"

DEVICE_ID="$1"
if [ -n "$DEVICE_ID" ]; then
  echo "Installing on device: $DEVICE_ID"
  flutter install -d "$DEVICE_ID"
else
  echo "Installing on default iOS device (use './install_ios.sh <id>' to pick one)..."
  flutter install
fi

echo ""
echo "=============================================="
echo "IF THE APP WON'T OPEN (Untrusted Developer):"
echo "=============================================="
echo "On your iPhone:"
echo "  1. Open  Settings → General → VPN & Device Management"
echo "     (or  Settings → General → Device Management)"
echo "  2. Under DEVELOPER APP, tap your developer profile"
echo "  3. Tap \"Trust <your profile>\""
echo "  4. Confirm with \"Trust\""
echo "  5. Open Travelino from the home screen"
echo ""
echo "You only need to do this once per device (or after a new profile)."
echo "=============================================="
