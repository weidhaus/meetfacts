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
subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
print('PASS: valid signed app includes the calendar entitlement')
