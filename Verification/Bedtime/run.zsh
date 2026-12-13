#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# Link the production window delegate without launching the real application.
sed '/^@main$/d' StudyBuddy/App/StudyBuddyApp.swift > "$scratch/StudyBuddyApp.swift"
cp StudyBuddy/Classroom/classroom.json "$scratch/"
swiftc "$scratch/StudyBuddyApp.swift" StudyBuddy/Usage/*.swift StudyBuddy/Classroom/**/*.swift Mobile/Shared/ClassroomAvatarView.swift StudyBuddy/Engine/*.swift StudyBuddy/Activity/*.swift StudyBuddy/Pet/*.swift \
  StudyBuddy/Tasks/*.swift StudyBuddy/UI/*.swift StudyBuddy/Window/*.swift \
  Verification/Bedtime/main.swift -o "$scratch/check"
mkdir -p "$scratch/home"
env CFFIXED_USER_HOME="$scratch/home" "$scratch/check" StudyBuddy/Resources/default_config.json "$scratch"
