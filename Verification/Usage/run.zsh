#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc StudyBuddy/Engine/CompanionSnapshot.swift StudyBuddy/Usage/{UsageDashboard,QuotaCommand,OpenAIQuota,ClaudeQuota}.swift \
  Verification/Usage/*.swift -o "$scratch/usage-checks"
"$scratch/usage-checks" "$@"
