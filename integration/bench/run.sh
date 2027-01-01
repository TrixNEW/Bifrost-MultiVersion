#!/bin/sh
# Measures the proxy with and without the plugin and 1.16.100 players, by
# adding versions.zig to Bifrost's own benchmark in a throwaway worktree.
#
#     integration/bench/run.sh <bifrost checkout> <revision> [scenarios and options]
#
# The scenarios are Bifrost's own, plus `versions` (native players only, which
# works on any revision) and `versions+plugin`.
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
bifrost=$(cd "${1:?usage: run.sh <bifrost checkout> <revision> [arguments]}" && pwd)
revision=${2:?usage: run.sh <bifrost checkout> <revision> [arguments]}
shift 2
(cd "$here" && zig build -Doptimize=ReleaseFast)

tree=$(mktemp -d)/bifrost
trap 'cd "$here"; git -C "$bifrost" worktree remove --force "$tree"; rm -rf "$(dirname "$tree")"' EXIT
git -C "$bifrost" worktree add --quiet --detach "$tree" "$revision"
if [ -d "$bifrost/zig-pkg" ]; then cp -r "$bifrost/zig-pkg" "$tree/"; fi
cp "$here/integration/bench/versions.zig" "$tree/tests/bench/"
python3 -I "$here/integration/bench/patch.py" "$tree/tests/bench/main.zig"
cd "$tree"
BIFROST_BENCH_PLUGIN=$here/zig-out/plugins/MultiVersion.so zig build bench -Doptimize=ReleaseFast -Dnative-prefix="$bifrost/.deps/native" -- "$@"
