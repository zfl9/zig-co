#!/usr/bin/env bash
# Fetch the upstream baseline this fork is diffed against, and measure the whole diff.
#
# Usage: ./work/tools/fetch-upstream-baseline.sh [--check] [-- <path>...]
#
#   --check   verify the existing baseline (or a fresh clone) against the pin, print nothing else
#   <path>    restrict the reported diff to these paths, as `git diff` takes them
#
# The baseline is a bare, depth-1 clone of the release tag, kept at `work/zig-src/.git-official` and
# ignored by git: it is re-derivable from the URL and the commit below, so version-controlling the
# objects would only trade a recipe for 36 MB of packed history that no review reads.
#
# Two prerequisites look like corruption when they are missing, and both are silent:
#
#  * `core.bare` must be off, or `--work-tree` is ignored and nothing compares against the checkout;
#  * a bare clone has no index, and `git diff <commit>` reads the index to decide what the work tree
#    even contains -- with an empty one, every file reports as deleted and the totals look like a
#    wholesale rewrite (`0 added / 949986 deleted` on this tree). `read-tree HEAD` fixes it.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_DIR="$ROOT_DIR/work/zig-src"
BASELINE="$SRC_DIR/.git-official"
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
    echo "cloning $UPSTREAM_URL at $UPSTREAM_TAG into ${BASELINE#"$ROOT_DIR"/}" >&2
    # `--depth 1` keeps the checkout to one tag's worth of objects (36 MB here); the tag object
    # itself is fetched, so `git diff 0.15.2` resolves. The clone prints a warning that the tag is
    # not a commit, which is what a shallow tag clone says and not a failure.
    git clone --bare --depth 1 --branch "$UPSTREAM_TAG" "$UPSTREAM_URL" "$BASELINE" >&2
fi

head_commit="$(git --git-dir="$BASELINE" rev-parse HEAD)"
if [ "$head_commit" != "$UPSTREAM_COMMIT" ]; then
    echo "baseline mismatch: HEAD is $head_commit, pinned $UPSTREAM_COMMIT" >&2
    echo "remove ${BASELINE#"$ROOT_DIR"/} and re-run to re-clone" >&2
    exit 1
fi

git --git-dir="$BASELINE" config core.bare false
git --git-dir="$BASELINE" read-tree HEAD

if [ "$check_only" -eq 1 ]; then
    echo "upstream baseline: OK ($UPSTREAM_TAG = ${UPSTREAM_COMMIT:0:8})"
    exit 0
fi

# Paths are resolved against the checkout, so the caller's working directory does not matter.
numstat="$(git --git-dir="$BASELINE" --work-tree="$SRC_DIR" diff --numstat "$UPSTREAM_TAG" -- "${paths[@]:-src}" "$@" 2>/dev/null || true)"
if [ -z "$numstat" ]; then
    echo "no diff against $UPSTREAM_TAG for the requested paths" >&2
    exit 1
fi
awk -v files=0 -v add=0 -v del=0 '
    $1 == "-" { next }   # binary files report "-"; they carry no line totals
    { files++; add += $1; del += $2 }
    END { printf "%d file(s), +%d/-%d against upstream\n", files, add, del }
' <<< "$numstat"
