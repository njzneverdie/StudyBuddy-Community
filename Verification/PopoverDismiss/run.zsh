#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc StudyBuddy/Engine/*.swift StudyBuddy/Activity/*.swift StudyBuddy/Pet/*.swift \
  StudyBuddy/Tasks/*.swift StudyBuddy/UI/*.swift StudyBuddy/Window/*.swift \
  Verification/PopoverDismiss/main.swift -o "$work/popover-dismiss"
"$work/popover-dismiss" StudyBuddy/Resources/default_config.json
