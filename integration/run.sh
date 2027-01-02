#!/bin/sh
# Runs join.zig inside the real proxy: builds the plugin, then adds the test
# to a throwaway worktree of a Bifrost checkout that has the protocol adapter
# interface and ran tools/setup-native. The checkout itself is not touched.
#
#     integration/run.sh ../bifrost [more zig build arguments]
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
bifrost=$(cd "${1:?usage: integration/run.sh <bifrost checkout> [zig build arguments]}" && pwd)
shift
(cd "$here" && zig build "$@")

tree=$(mktemp -d)/bifrost
trap 'cd "$here"; git -C "$bifrost" worktree remove --force "$tree"; rm -rf "$(dirname "$tree")"' EXIT
git -C "$bifrost" worktree add --quiet --detach "$tree" HEAD
# Packages already fetched for the checkout are not fetched again
if [ -d "$bifrost/zig-pkg" ]; then cp -r "$bifrost/zig-pkg" "$tree/"; fi
parts=$tree/tests/integration/multiversion
mkdir "$parts"
cp "$here/src/wire.zig" "$here/src/v419/tables.zig" "$parts/"
cp -r "$here/src/v419/data" "$parts/"
printf 'pub const plugin = "%s";\n' "$here/zig-out/plugins/MultiVersion.so" > "$parts/options.zig"
cp "$here/integration/join.zig" "$tree/tests/integration/multiversion.zig"
printf '\ntest {\n    _ = @import("integration/multiversion.zig");\n}\n' >> "$tree/tests/root.zig"
cd "$tree"
zig build test -Dnative-prefix="$bifrost/.deps/native" -Dtest-filter="a 1.16.100 client" --summary all "$@"
