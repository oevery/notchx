#!/bin/sh
# Magpie copies the plugin. Always run the signed bridge from the installed app.
for app in "/Applications/NotchX.app" "$HOME/Applications/NotchX.app"; do
    helper="$app/Contents/Helpers/NotchXAgentBridge"
    if [ -f "$helper" ] && [ -x "$helper" ]; then
        exec "$helper" "$@"
    fi
done
exit 0
