# SPDX-License-Identifier: MIT
# Copyright (c) 2026 gachlab
#
# Shared Android E2E helper. Source it; do not execute it.
#
# tap_id <resource-id> — taps the center of the WebView element with that HTML id,
# resolved from the live UIAutomator hierarchy (device-resolution independent).
tap_id() {
  local rid="$1" coords=""
  for _ in 1 2 3 4 5; do
    adb shell uiautomator dump /sdcard/u.xml >/dev/null 2>&1 || true
    adb pull /sdcard/u.xml /tmp/u.xml >/dev/null 2>&1 || true
    coords=$(python3 -c "
import re,sys
try: xml=open('/tmp/u.xml').read()
except Exception: sys.exit(1)
m=re.search(r'resource-id=\"${rid}\"[^>]*bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]\"', xml) \
  or re.search(r'bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]\"[^>]*resource-id=\"${rid}\"', xml)
if not m: sys.exit(1)
x1,y1,x2,y2=map(int,m.groups()); print((x1+x2)//2,(y1+y2)//2)
") && [ -n "$coords" ] && break
    sleep 1
  done
  [ -z "$coords" ] && { echo "  ! button id '$rid' not found"; return 1; }
  adb shell input tap $coords
}
