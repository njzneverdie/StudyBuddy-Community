#!/bin/zsh
set -eu
cd "${0:A:h:h}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
entry=Verification/main.swift
extra=()
runtime=()
if [[ "${1:-}" == --focus ]]; then
  entry=Verification/FocusSchedule/main.swift
  # Run the shipping timer callback without starting the installed app or its integrations.
  sed '/^@main$/d' StudyBuddy/App/StudyBuddyApp.swift > "$scratch/StudyBuddyApp.swift"
  cp StudyBuddy/Classroom/classroom.json "$scratch/"
  extra=("$scratch/StudyBuddyApp.swift" StudyBuddy/Usage/*.swift StudyBuddy/Classroom/**/*.swift Mobile/Shared/ClassroomAvatarView.swift Verification/FocusSchedule/Hidden.swift)
  mkdir -p "$scratch/home"
  runtime=(env CFFIXED_USER_HOME="$scratch/home")
  shift
elif [[ "${1:-}" == --body ]]; then
  entry=Verification/BodyCondition/main.swift
  shift
elif [[ "${1:-}" == --hobbies ]]; then
  entry=Verification/Hobbies/main.swift
  shift
elif [[ "${1:-}" == --scene ]]; then
  entry=Verification/PetScene/main.swift
  shift
fi
swiftc StudyBuddy/Engine/*.swift StudyBuddy/Activity/*.swift StudyBuddy/Pet/*.swift StudyBuddy/Tasks/*.swift StudyBuddy/UI/*.swift StudyBuddy/Window/*.swift "${extra[@]}" "$entry" -o "$scratch/checks"
"${runtime[@]}" "$scratch/checks" StudyBuddy/Resources/default_config.json "$@"
