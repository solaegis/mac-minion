#!/bin/zsh
# Runs the in-app self-test against a fresh store in /tmp. Exit code 0 when every check passed.
# Launches through `open -g` so the run stays behind the app in use and does not take the keyboard.
set -u
rm -rf ~/Library/Saved\ Application\ State/com.solaegis.macminion.savedState
store=/tmp/MacMinion-self
rm -rf $store
app=$HOME/Applications/MacMinion.app
temps=()
trap 'rm -f -- $temps' EXIT
trap 'exit 130' INT; trap 'exit 143' TERM
log=$(mktemp -t macminion-selftest); temps+=($log)
open -W -n -g --env APP_STORE=$store --stdout $log --stderr $log "$app" --args --selftest -ApplePersistenceIgnoreState YES
cat $log
grep -q '^SELFTEST PASS' $log
