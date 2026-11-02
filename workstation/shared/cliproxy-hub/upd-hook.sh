#!/bin/sh
# upd hook, installed as ~/.config/upd.d/90-cliproxy-hub by cliproxy-hub.sh.
# Exit 3 tells upd "skipped": this machine was never pointed at a hub, or no
# tool on it takes the model list (cliproxy-hub-sync --hook exits 3 then). Any
# other sync status is mapped, not passed through, so a failure never reads
# as a skip.

if [ ! -f "$HOME/.config/cliproxy-hub/config.json" ]; then
    echo "no ~/.config/cliproxy-hub/config.json: this machine does not use a cliproxy-hub"
    exit 3
fi
sync="$HOME/.local/bin/cliproxy-hub-sync"
if [ ! -x "$sync" ]; then
    echo "$sync is missing; run workstation/shared/cliproxy-hub/cliproxy-hub.sh again"
    exit 1
fi
"$sync" --hook
case $? in
    0) exit 0 ;;
    3) exit 3 ;;
    *) exit 1 ;;
esac
