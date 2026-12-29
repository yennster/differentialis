source tmpshots/lib.sh
for k in $WHICH; do for f in $D/$k-a.png; do log "$(lim 120 /tmp/probe info $f 2>&1)"
 for m in thumb draw drawlow; do log "$(lim 120 /tmp/probe $m $f 1 2>&1)"; done; log "$(lim 120 /tmp/probe thumb $f 3 2>&1)"; done; done
for f in $D/bad-*; do [ -e $f ] && log "$(lim 60 /tmp/probe info $f 2>&1)"; done; true
