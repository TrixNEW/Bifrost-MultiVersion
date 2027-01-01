//! Native packets on their way to a 1.16.100 client.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Reader = wire.Reader;
const Error = wire.Error;
