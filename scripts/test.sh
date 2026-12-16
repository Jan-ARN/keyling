#!/bin/bash
# The test run CI does: builds if needed, then skips what a plain Mac or the CI runner can't run.
#   scripts/test.sh [--filter <Suite>] [other swift test arguments]
set -euo pipefail
cd "$(dirname "$0")/.."

SANDBOX_ARGS=()
# Sandboxes can't nest, so inside Keyling's own sandbox SwiftPM must not start one.
if [[ ${KEYLING_SANDBOX:-} == 1 ]]; then SANDBOX_ARGS=(--disable-sandbox); fi

swift build --build-tests ${SANDBOX_ARGS[@]+"${SANDBOX_ARGS[@]}"}
# DeleteGuard and ShellSandbox need sandbox-exec nesting or the real home folder; the other
# skips need Touch ID or Google's adb, which a CI runner lacks.
swift test --skip-build ${SANDBOX_ARGS[@]+"${SANDBOX_ARGS[@]}"} \
    --skip DeleteGuard \
    --skip ShellSandbox \
    --skip testTheRealAdbPassesIfInstalled \
    --skip testAPolicyChangeKeepsTheIcon \
    --skip testExtraRuleUnderAHardDenyIsRefusedBeforeAnyPrompt \
    "$@"
