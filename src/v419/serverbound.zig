//! 1.16.100 packets on their way to a native backend.
const std = @import("std");
const wire = @import("../wire.zig");
const root = @import("root.zig");
const Ctx = root.R.Ctx;
const Pipe = wire.Pipe;
const Reader = wire.Reader;
const Error = wire.Error;
