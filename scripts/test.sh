#!/bin/bash
# The test run CI does: builds if needed, then skips what a plain Mac or the CI runner can't run.
#   scripts/test.sh [--filter <Suite>] [other swift test arguments]
#   scripts/test.sh --all [...]   also the sandbox suites and the Touch ID and adb tests: run it on your own Mac
set -euo pipefail
cd "$(dirname "$0")/.."

ALL=0
if [[ ${1:-} == --all ]]; then
    ALL=1; shift
    if [[ ${KEYLING_SANDBOX:-} == 1 ]]; then
        echo "scripts/test.sh --all: the sandbox suites can't run inside Keyling's sandbox; run it in your own terminal" >&2
        exit 1
    fi
fi

SANDBOX_ARGS=()
# Sandboxes can't nest, so inside Keyling's own sandbox SwiftPM must not start one.
if [[ ${KEYLING_SANDBOX:-} == 1 ]]; then SANDBOX_ARGS=(--disable-sandbox); fi

swift build --build-tests ${SANDBOX_ARGS[@]+"${SANDBOX_ARGS[@]}"}
if [[ $ALL == 1 ]]; then exec swift test --skip-build "$@"; fi
# DeleteGuard and ShellSandbox need sandbox-exec nesting or the real home folder; the other
# skips need Touch ID or Google's adb, which a CI runner lacks.
swift test --skip-build ${SANDBOX_ARGS[@]+"${SANDBOX_ARGS[@]}"} \
    --skip DeleteGuard \
    --skip ShellSandbox \
    --skip testTheRealAdbPassesIfInstalled \
    --skip testAPolicyChangeKeepsTheIcon \
    --skip testExtraRuleUnderAHardDenyIsRefusedBeforeAnyPrompt \
    "$@"
