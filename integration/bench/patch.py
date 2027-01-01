#!/usr/bin/env python3
"""Adds the versions scenario to a throwaway copy of Bifrost's benchmark."""
import sys

path = sys.argv[1]
text = open(path).read()
for old, new in [
    ('const managed = @import("managed.zig");\n', 'const managed = @import("managed.zig");\nconst versions = @import("versions.zig");\n'),
    ('std.mem.eql(u8, arg, "packet-dispatch") or', 'std.mem.startsWith(u8, arg, "versions") or std.mem.eql(u8, arg, "packet-dispatch") or'),
    ('        if (std.mem.eql(u8, name, "relay")) try relayScenario(&env);\n', '        if (std.mem.startsWith(u8, name, "versions")) try versions.run(&env, std.mem.eql(u8, name, "versions+plugin"));\n        if (std.mem.eql(u8, name, "relay")) try relayScenario(&env);\n'),
    ('        if (std.mem.eql(u8, setup, "inject-player")) {\n', '        if (std.mem.startsWith(u8, setup, "versions")) {\n            config.raknet_bind = harness.loopback(0);\n            config.raknet_handshakes_per_second_per_ip = 100_000;\n            if (std.mem.endsWith(u8, setup, "+plugin")) try versions.load(&plugins, init.io, init.environ_map);\n        } else if (std.mem.eql(u8, setup, "inject-player")) {\n'),
    ('    defer workers.destroy();\n    defer plugins.unload();\n', '    defer workers.destroy();\n    defer plugins.unload();\n    for (workers.proxies) |proxy| if (proxy.managed) |*shared| versions.trust(shared);\n'),
    ('    fn startProxy(', '    pub fn startProxy('),
    ('workers.localAddress().getPort()', '(workers.raknetAddress() orelse workers.localAddress()).getPort()'),
]:
    if text.count(old) != 1:
        sys.exit(f"{path}: expected once: {old!r}")
    text = text.replace(old, new)
open(path, "w").write(text)
