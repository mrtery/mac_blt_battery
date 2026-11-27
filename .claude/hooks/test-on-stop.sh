#!/bin/sh
# Stop hook: run swift test when Swift sources changed. Exit 2 sends Claude back to fix (exit 1 would not).
input=$(cat)
# Don't loop forever: if this hook already sent Claude back once, let it stop.
printf '%s' "$input" | grep -q '"stop_hook_active": *true' && exit 0
cd "$CLAUDE_PROJECT_DIR" || exit 0
if git diff --quiet HEAD -- Sources Tests Package.swift && [ -z "$(git ls-files --others --exclude-standard -- Sources Tests)" ]; then
  exit 0
fi
if ! out=$(swift test 2>&1); then
  printf 'swift test failed. Fix it before finishing:\n%s\n' "$(printf '%s' "$out" | tail -40)" >&2
  exit 2
fi
exit 0
