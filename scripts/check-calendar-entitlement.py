#!/usr/bin/env python3
"""Check the signed app, not a source plist: TCC rejects missing entitlements."""
import plistlib
import subprocess
import sys

app = sys.argv[1]
result = subprocess.run(
    ['codesign', '--display', '--entitlements', ':-', app],
    check=True, capture_output=True,
)
entitlements = plistlib.loads(result.stdout) if result.stdout.strip() else {}
if entitlements.get('com.apple.security.personal-information.calendars') is not True:
    sys.exit('FAIL: signed Meetfacts app lacks the calendar entitlement; macOS will refuse the permission prompt')
if entitlements.get('com.apple.security.device.audio-input') is not True:
    sys.exit('FAIL: signed Meetfacts app lacks the audio-input entitlement; the microphone will record silence')
subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
print('PASS: valid signed app includes the calendar and audio-input entitlements')
