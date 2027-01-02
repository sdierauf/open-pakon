#!/bin/bash
# Build Swift test targets once and execute independent .xctest bundles in parallel.
#
# Usage:
#   packaging/scripts/run-tests.sh [--config debug|release] [--skip Target]... [--only Target]... [--filter Regex] [--jobs N]

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"

CONFIG="debug"
FILTER=""
JOBS="${PAKON_TEST_JOBS:-}"
SKIP_TARGETS=()
ONLY_TARGETS=()

while [ $# -gt 0 ]; do
    case "$1" in
        -c|--config)
            [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 2; }
            CONFIG="$2"
            shift 2
            ;;
        --skip)
            [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 2; }
            SKIP_TARGETS+=("$2")
            shift 2
            ;;
        --only)
            [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 2; }
            ONLY_TARGETS+=("$2")
            shift 2
            ;;
        --filter)
            [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 2; }
            FILTER="$2"
            shift 2
            ;;
        -j|--jobs)
            [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 2; }
            JOBS="$2"
            shift 2
            ;;
        -h|--help)
            sed -n '2,5p' "$0"
            exit 0
            ;;
        *)
            echo "unknown option: $1" >&2
            exit 2
            ;;
    esac
done

case "$CONFIG" in
    debug|release) ;;
    *)
        echo "config must be 'debug' or 'release', got '$CONFIG'" >&2
        exit 2
        ;;
esac

if [ -z "$JOBS" ]; then
    NCPUS="$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"
    JOBS=$(( NCPUS / 4 ))
    [ "$JOBS" -lt 4 ] && JOBS=4
    [ "$JOBS" -gt 6 ] && JOBS=6
fi

if ! [[ "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "jobs must be a positive integer, got '$JOBS'" >&2
    exit 2
fi

cd "$REPO"

# 1. Build all test targets once.
swift build -c "$CONFIG" --build-tests

BIN_DIR="$(swift build -c "$CONFIG" --build-tests --show-bin-path)"

# 2. Discover active test targets from Package.swift manifest (avoids running stale
#    .xctest bundles left in .build/ after a target rename or removal), falling back
#    to $BIN_DIR/*.xctest if dump-package is unavailable.
ALL_TARGETS=()
if command -v python3 >/dev/null 2>&1; then
    while IFS= read -r name; do
        [ -n "$name" ] && ALL_TARGETS+=("$name")
    done < <(
        swift package dump-package 2>/dev/null | python3 -c '
import json, sys
try:
    pkg = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for t in pkg.get("targets", []):
    if t.get("type") == "test":
        print(t["name"])
' 2>/dev/null || true
    )
fi

if [ ${#ALL_TARGETS[@]} -eq 0 ]; then
    shopt -s nullglob
    for bundle in "$BIN_DIR"/*.xctest; do
        name="$(basename "$bundle" .xctest)"
        ALL_TARGETS+=("$name")
    done
    shopt -u nullglob
fi

if [ ${#ALL_TARGETS[@]} -eq 0 ]; then
    echo "ERROR: no test targets found in $BIN_DIR" >&2
    exit 1
fi

array_contains() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        [ "$item" = "$needle" ] && return 0
    done
    return 1
}

# Validate --only and --skip names loudly so typos never silently pass.
for target in ${ONLY_TARGETS[@]+"${ONLY_TARGETS[@]}"}; do
    if ! array_contains "$target" "${ALL_TARGETS[@]}"; then
        echo "ERROR: unknown --only target '$target' (available: ${ALL_TARGETS[*]})" >&2
        exit 2
    fi
done
for target in ${SKIP_TARGETS[@]+"${SKIP_TARGETS[@]}"}; do
    if ! array_contains "$target" "${ALL_TARGETS[@]}"; then
        echo "ERROR: unknown --skip target '$target' (available: ${ALL_TARGETS[*]})" >&2
        exit 2
    fi
done

# Schedule heaviest targets first (longest processing time first) so the critical path starts at t=0.
PRIORITY_ORDER=(
    PakonE2ETests
    PakonImageFrontierTests
    PakonImageTests
    PakonUITests
    PakonCoreTests
    PakonScanTests
    PakonProtoTests
    PakonSidecarTests
    PakonUSBTests
)

ORDERED_TARGETS=()
for p in "${PRIORITY_ORDER[@]}"; do
    if array_contains "$p" "${ALL_TARGETS[@]}"; then
        ORDERED_TARGETS+=("$p")
    fi
done
for t in "${ALL_TARGETS[@]}"; do
    if ! array_contains "$t" ${ORDERED_TARGETS[@]+"${ORDERED_TARGETS[@]}"}; then
        ORDERED_TARGETS+=("$t")
    fi
done

SELECTED_TARGETS=()
UNSELECTED_TARGETS=()
for t in "${ORDERED_TARGETS[@]}"; do
    if [ ${#ONLY_TARGETS[@]} -gt 0 ] && ! array_contains "$t" "${ONLY_TARGETS[@]}"; then
        UNSELECTED_TARGETS+=("$t")
        continue
    fi
    if [ ${#SKIP_TARGETS[@]} -gt 0 ] && array_contains "$t" "${SKIP_TARGETS[@]}"; then
        UNSELECTED_TARGETS+=("$t")
        continue
    fi
    SELECTED_TARGETS+=("$t")
done

if [ ${#SELECTED_TARGETS[@]} -eq 0 ]; then
    echo "ERROR: no test targets matched selection (only='${ONLY_TARGETS[*]:-}', skip='${SKIP_TARGETS[*]:-}')" >&2
    exit 1
fi

# 3. Locate swiftpm-testing-helper and Testing.framework runtime paths.
DEV="${DEVELOPER_DIR:-$(xcode-select -p)}"
HELPER=""
for candidate in \
    "$DEV/usr/libexec/swift/pm/swiftpm-testing-helper" \
    "$DEV/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper"; do
    if [ -x "$candidate" ]; then
        HELPER="$candidate"
        break
    fi
done

append_path() {
    local current="$1"
    local dir="$2"
    if [ -d "$dir" ]; then
        if [ -n "$current" ]; then
            printf '%s:%s' "$current" "$dir"
        else
            printf '%s' "$dir"
        fi
    else
        printf '%s' "$current"
    fi
}

FW_PATH=""
for d in \
    "$DEV/Library/Developer/Frameworks" \
    "$DEV/Developer/Library/Frameworks" \
    "$DEV/Platforms/MacOSX.platform/Developer/Library/Frameworks"; do
    FW_PATH="$(append_path "$FW_PATH" "$d")"
done

LIB_PATH=""
for d in \
    "$DEV/Library/Developer/usr/lib" \
    "$DEV/Platforms/MacOSX.platform/Developer/usr/lib" \
    "$DEV/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx" \
    "$DEV/usr/lib/swift/macosx"; do
    LIB_PATH="$(append_path "$LIB_PATH" "$d")"
done

# Fall back to standard sequential `swift test` if swiftpm-testing-helper is unavailable.
# Use --skip for unselected targets so combining --only with --filter intersects cleanly.
if [ -z "$HELPER" ] || [ -z "$FW_PATH" ]; then
    FALLBACK_ARGS=(-c "$CONFIG" --skip-build --disable-xctest --enable-swift-testing)
    for u in ${UNSELECTED_TARGETS[@]+"${UNSELECTED_TARGETS[@]}"}; do
        FALLBACK_ARGS+=(--skip "$u")
    done
    if [ -n "$FILTER" ]; then
        FALLBACK_ARGS+=(--filter "$FILTER")
    fi
    exec swift test "${FALLBACK_ARGS[@]}"
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pakon-tests.XXXXXX")"
ACTIVE_PIDS=()
ACTIVE_TARGETS=()

cleanup() {
    local pid
    for pid in ${ACTIVE_PIDS[@]+"${ACTIVE_PIDS[@]}"}; do
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            pkill -P "$pid" 2>/dev/null || true
            kill "$pid" 2>/dev/null || true
        fi
    done
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

now_ms() {
    perl -MTime::HiRes=time -e 'printf "%.0f\n", time()*1000'
}

run_one_target() {
    local target="$1"
    local log="$TMP_DIR/$target.log"
    local status_file="$TMP_DIR/$target.status"
    local bin="$BIN_DIR/$target.xctest/Contents/MacOS/$target"
    local t0 t1 rc helper_pid=""

    if [ ! -x "$bin" ]; then
        printf 'missing test binary at %s\n' "$bin" >"$log"
        printf '1 0\n' >"$status_file"
        return 1
    fi

    local helper_args=(--test-bundle-path "$bin" --testing-library swift-testing)
    if [ -n "$FILTER" ]; then
        helper_args+=(--filter "$FILTER")
    fi

    trap 'if [ -n "$helper_pid" ]; then kill "$helper_pid" 2>/dev/null || true; fi; exit 143' INT TERM

    t0="$(now_ms)"
    set +e
    DYLD_FRAMEWORK_PATH="$FW_PATH${DYLD_FRAMEWORK_PATH:+:$DYLD_FRAMEWORK_PATH}" \
    DYLD_LIBRARY_PATH="$LIB_PATH${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
        "$HELPER" "${helper_args[@]}" >"$log" 2>&1 &
    helper_pid=$!
    wait "$helper_pid"
    rc=$?
    helper_pid=""
    set -e
    t1="$(now_ms)"
    printf '%d %d\n' "$rc" "$((t1 - t0))" >"$status_file"
    return "$rc"
}

TOTAL_T0="$(now_ms)"
FAILED_TARGETS=()
MATCHED_TARGETS=0

echo "==> Running ${#SELECTED_TARGETS[@]} test target(s) in parallel (config=$CONFIG, jobs=$JOBS)"

reap_finished() {
    local new_pids=()
    local new_targets=()
    local idx
    for idx in "${!ACTIVE_PIDS[@]}"; do
        local pid="${ACTIVE_PIDS[$idx]}"
        local target="${ACTIVE_TARGETS[$idx]}"
        if kill -0 "$pid" 2>/dev/null; then
            new_pids+=("$pid")
            new_targets+=("$target")
        else
            wait "$pid" 2>/dev/null || true
            local rc=1 dur_ms=0
            if [ -f "$TMP_DIR/$target.status" ]; then
                read -r rc dur_ms <"$TMP_DIR/$target.status" || true
            fi
            local dur_s
            dur_s="$(awk -v ms="$dur_ms" 'BEGIN { printf "%.2f", ms/1000.0 }')"
            local summary
            summary="$(grep -E 'Test run with .* (passed|failed)' "$TMP_DIR/$target.log" | tail -n 1 || true)"
            if [ "$rc" -eq 0 ]; then
                MATCHED_TARGETS=$((MATCHED_TARGETS + 1))
                printf '  PASS  %-26s (%6ss)  %s\n' "$target" "$dur_s" "$summary"
            elif [ -n "$FILTER" ] && [ "$rc" -eq 69 ]; then
                # Swift Testing exits 69 (EX_UNAVAILABLE / no matching tests) when --filter matches 0 tests in this bundle.
                printf '  SKIP  %-26s (%6ss)  (no tests matching filter)\n' "$target" "$dur_s"
            else
                MATCHED_TARGETS=$((MATCHED_TARGETS + 1))
                printf '  FAIL  %-26s (%6ss)  exit=%d %s\n' "$target" "$dur_s" "$rc" "$summary"
                FAILED_TARGETS+=("$target")
            fi
        fi
    done
    ACTIVE_PIDS=(${new_pids[@]+"${new_pids[@]}"})
    ACTIVE_TARGETS=(${new_targets[@]+"${new_targets[@]}"})
}

for target in "${SELECTED_TARGETS[@]}"; do
    while [ ${#ACTIVE_PIDS[@]} -ge "$JOBS" ]; do
        sleep 0.1
        reap_finished
    done
    run_one_target "$target" &
    pid=$!
    ACTIVE_PIDS+=("$pid")
    ACTIVE_TARGETS+=("$target")
done

while [ ${#ACTIVE_PIDS[@]} -gt 0 ]; do
    sleep 0.1
    reap_finished
done

TOTAL_T1="$(now_ms)"
TOTAL_S="$(awk -v ms="$((TOTAL_T1 - TOTAL_T0))" 'BEGIN { printf "%.2f", ms/1000.0 }')"

if [ ${#FAILED_TARGETS[@]} -gt 0 ]; then
    echo ""
    echo "==> ${#FAILED_TARGETS[@]} test target(s) FAILED in ${TOTAL_S}s: ${FAILED_TARGETS[*]}"
    for target in "${FAILED_TARGETS[@]}"; do
        echo ""
        echo "==================== FAILURE LOG: $target ===================="
        cat "$TMP_DIR/$target.log"
    done
    exit 1
fi

if [ -n "$FILTER" ] && [ "$MATCHED_TARGETS" -eq 0 ]; then
    echo "ERROR: filter '$FILTER' matched 0 tests across ${#SELECTED_TARGETS[@]} target(s)" >&2
    exit 1
fi

echo "==> All $MATCHED_TARGETS matched test target(s) passed in ${TOTAL_S}s"
