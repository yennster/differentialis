#!/bin/bash
(. tmpshots/look.sh); mv shots/log.txt shots/log-look.txt; rm -rf /tmp/m; killall vdisplay; sleep 3; (. tmpshots/a11y.sh); cat shots/log-look.txt shots/log.txt > /tmp/l; mv /tmp/l shots/log.txt; rm shots/log-look.txt
