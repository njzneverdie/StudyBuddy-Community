#!/bin/zsh
set -eu
cd -- "${0:A:h}"
/usr/bin/python3 -B invite.py start --recipient "$(id -F)"
open -t "$HOME/Library/Application Support/StudyBuddy/FamilyInbox/給家人的邀請.txt"
