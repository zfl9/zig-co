#!/bin/bash
# Fetch the pinned upstream baseline and measure the divergence diff.
#
# Usage: ./work/fetch-upstream-baseline.sh [--check] [-- <path>...]
#
# Without paths, diffs upstream's top-level entries and prints both the full total and the code-face
# total excluding `.gitignore`, `.github/` and `README.md`. With paths, prints one total.
# The baseline is a bare depth-1 clone at `.git-upstream`; the script fixes `core.bare` and reads
# the tree index so `git diff --work-tree` compares against the checkout.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
# The work tree is the repository root: the fork vendors upstream's tree in place, so the same
# tree also carries directories upstream never had (docs/, tests*/, work/, research/). Diffing all of
# it would report every one of them as an addition, so an unspecified pathspec means upstream's
# own top-level entries, read from the baseline instead of restated here.
SRC_DIR="$PROJ_ROOT"
BASELINE="$PROJ_ROOT/.git-upstream"
UPSTREAM_URL="https://github.com/ziglang/zig.git"
UPSTREAM_TAG="0.15.2"
# Commit the tag resolves to. A tag is a moving name in principle and this number is the contract the
# recorded totals were measured against, so a baseline that disagrees is reported rather than used.
UPSTREAM_COMMIT="e4cbd752c8c05f131051f8c873cff7823177d7d3"

check_only=0
paths=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --check) check_only=1 ;;
        --) shift; while [ "$#" -gt 0 ]; do paths+=("$1"); shift; done; continue ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "usage: $0 [--check] [-- <path>...]" >&2; exit 2 ;;
    esac
    shift
done

if [ ! -d "$BASELINE" ]; then
    echo "cloning $UPSTREAM_URL at $UPSTREAM_TAG into ${BASELINE#"$PROJ_ROOT"/}" >&2
    # `--depth 1` keeps the checkout to one tag's worth of objects (36 MB here); the tag object
    # itself is fetched, so `git diff 0.15.2` resolves. The clone prints a warning that the tag is
    # not a commit, which is what a shallow tag clone says and not a failure.
    git clone --bare --depth 1 --branch "$UPSTREAM_TAG" "$UPSTREAM_URL" "$BASELINE" >&2
fi

head_commit="$(git --git-dir="$BASELINE" rev-parse HEAD)"
if [ "$head_commit" != "$UPSTREAM_COMMIT" ]; then
    echo "baseline mismatch: HEAD is $head_commit, pinned $UPSTREAM_COMMIT" >&2
    echo "remove ${BASELINE#"$PROJ_ROOT"/} and re-run to re-clone" >&2
    exit 1
fi

git --git-dir="$BASELINE" config core.bare false
git --git-dir="$BASELINE" read-tree HEAD

if [ "$check_only" -eq 1 ]; then
    echo "upstream baseline: OK ($UPSTREAM_TAG = ${UPSTREAM_COMMIT:0:8})"
    exit 0
fi

explicit_paths=1
if [ "${#paths[@]}" -eq 0 ]; then
    explicit_paths=0
    # Upstream's own top-level entries. The fork's two renames (.github -> .github-upstream,
    # README.md -> README-upstream.md) surface here as a delete plus an add, and the .gitignore
    # block as an append; the code-face total below excludes those three so that the number can be
    # compared with the divergence ledger without re-deriving the exclusion each time.
    mapfile -t paths < <(git --git-dir="$BASELINE" ls-tree --name-only "$UPSTREAM_TAG")
fi

# Paths are resolved against the checkout, so the caller's working directory does not matter.
total() {
    local numstat
    numstat="$(git --git-dir="$BASELINE" --work-tree="$SRC_DIR" diff --numstat "$UPSTREAM_TAG" -- "$@" 2>/dev/null || true)"
    if [ -z "$numstat" ]; then
        return 1
    fi
    awk -v files=0 -v add=0 -v del=0 '
        $1 == "-" { next }   # binary files report "-"; they carry no line totals
        { files++; add += $1; del += $2 }
        END { printf "%d file(s), +%d/-%d", files, add, del }
    ' <<< "$numstat"
}

if ! all="$(total "${paths[@]}")"; then
    echo "no diff against $UPSTREAM_TAG for the requested paths" >&2
    exit 1
fi
echo "$all against upstream"

if [ "$explicit_paths" -eq 0 ]; then
    # Same diff minus the two rename groups and the append-only root file: the accounting the
    # divergence ledger quotes as the fork's intrusion into upstream's sources.
    if ! code="$(total "${paths[@]}" ':(exclude).gitignore' ':(exclude).github' ':(exclude)README.md')"; then
        echo "no code-face diff against $UPSTREAM_TAG" >&2
        exit 1
    fi
    echo "  code face (excludes .gitignore, README.md, .github): $code"
fi
