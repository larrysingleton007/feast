#!/usr/bin/env bash
# Fork experiment. A separate process for each interpreter isolates shell state.
set -euo pipefail

run_all() {
    local mode=$1 version rc result=0
    for version in 3.11 3.12 3.13; do
        rc=0
        echo "::group::Python $version ($mode)"
        bash "$0" "$mode" "$version" || rc=$?
        echo "::endgroup::"
        echo "Python $version exit=$rc"
        if [[ $rc -ne 0 ]]; then
            result=1
        fi
    done
    return "$result"
}

case "$1" in
    probe)
        rc=0
        output=$(run_all simulate) || rc=$?
        echo "$output"
        test "$rc" = 1
        grep -qx 'Python 3.11 exit=0' <<< "$output"
        grep -qx 'Python 3.12 exit=42' <<< "$output"
        grep -qx 'Python 3.13 exit=0' <<< "$output"
        exit 0
        ;;
    simulate)
        if [[ $2 == 3.12 ]]; then exit 42; fi
        exit 0
        ;;
    run)
        results="$RUNNER_TEMP/trial-results"
        mkdir -p "$results"
        printf 'Commit %s, cache hit %s\n' "$GITHUB_SHA" "${CACHE_HIT:-false}" > "$results/summary.md"
        trap 'exit 130' INT TERM
        rc=0
        run_all suite || rc=$?
        cat "$results/summary.md"
        cat "$results/summary.md" >> "$GITHUB_STEP_SUMMARY"
        exit "$rc"
        ;;
    suite) version=$2 ;;
    *) exit 2 ;;
esac

case "$version" in 3.11|3.12|3.13) ;; *) exit 2 ;; esac
results="$RUNNER_TEMP/trial-results"
root=$PWD
temp=$(mktemp -d "$RUNNER_TEMP/feast-$version.XXXXXXXX")
checkout="$temp/source"
start=$SECONDS
test_seconds=0
sample_disk() {
    df -kP "$temp" | awk 'NR == 2 { print $4 }' >> "$temp/free"
}
sample_disk
while sleep 5; do sample_disk; done &
monitor=$!
finish() {
    local rc=$? minimum
    trap - EXIT
    kill "$monitor" 2>/dev/null || true
    wait "$monitor" 2>/dev/null || true
    sample_disk
    minimum=$(awk 'NR==1 || $1 < m {m=$1} END {print m}' "$temp/free")
    cd "$root"
    if [[ -f "$checkout/.git" ]]; then
        git worktree remove --force "$checkout" || rc=1
    fi
    uv cache prune --ci || rc=1
    printf '\n- Python %s, exit %s, total %ss, testing %ss, minimum free %s KiB\n' \
        "$version" "$rc" "$((SECONDS-start))" "$test_seconds" "$minimum" >> "$results/summary.md"
    if [[ -f "$results/$version.txt" ]]; then
        cat "$results/$version.txt" >> "$results/summary.md"
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT TERM

git worktree add --quiet --detach "$checkout" "$GITHUB_SHA"
cd "$checkout"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
export PYTHON="$version" UV_NO_SYNC=1
uv venv --python "$(command -v "python$version")" .venv
source .venv/bin/activate
test "$(python --version | cut -d' ' -f2 | cut -d. -f1,2)" = "$version"
python --version
export UV_COMPILE_BYTECODE=1
make install-python-dependencies-ci
uv run --no-sync python -m compileall -q -j 0 sdk/python/feast
unset UV_COMPILE_BYTECODE

export PYTEST_UNIT_WORKERS=4 RAY_DISABLE_RUNTIME_ENV_HOOK=1 PYTHONDONTWRITEBYTECODE=1
export PYSPARK_PYTHON="$PWD/.venv/bin/python" PYSPARK_DRIVER_PYTHON="$PWD/.venv/bin/python"
export PYTHONPATH="$PWD/sdk/python:$PWD/.venv/lib/python$version/site-packages"
uv run --no-sync python "$root/.github/verify-macos-trial.py" "$version"
sample_disk
rc=0
before_tests=$SECONDS
make test-python-unit > "$temp/pytest.log" 2>&1 || rc=$?
test_seconds=$((SECONDS-before_tests))
tail -35 "$temp/pytest.log"
if [[ $rc -ne 0 ]]; then
    grep -E 'FAILED|ERROR|^E ' "$temp/pytest.log" | tail -100 || true
fi
perl -pe 's/\e\[[0-9;]*m//g' "$temp/pytest.log" | grep -E '[0-9]+ passed' | tail -1 > "$results/$version.txt" || true
test -s "$results/$version.txt"
test -s coverage.xml
cp coverage.xml "$results/coverage-$version.xml"
exit "$rc"
