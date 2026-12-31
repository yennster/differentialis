#!/bin/bash
mkdir -p shots; ARGS=(-project Differentialis.xcodeproj -scheme Differentialis -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build)
( xcodebuild test-without-building "${ARGS[@]}" -only-testing:DifferentialisTests/RowTableTests > shots/log.txt 2>&1; echo "exit $?" >> shots/log.txt; touch /tmp/finished ) &
for i in $(seq 1 60); do sleep 2; [ -f /tmp/finished ] && break; done
[ -f /tmp/finished ] || { P=$(pgrep -x Differentialis | head -1); sample $P 3 -file shots/hang.txt > /dev/null; echo HUNG >> shots/log.txt; screencapture -x shots/hang.png; }
grep -v "^    \|^$" shots/log.txt | tail -60; tail -1 shots/log.txt | grep -q "exit 0"
