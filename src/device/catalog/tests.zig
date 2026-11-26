//! The test root of the device catalog's leaf files: it imports only `std`
//! and `core`, so its binary is small and its run takes seconds. Each
//! file's oracles are named in the file.

test {
    _ = @import("test_descriptor.zig");
    _ = @import("test_params.zig");
    _ = @import("test_provenance.zig");
    _ = @import("test_binder.zig");
    _ = @import("test_arrays.zig");
    _ = @import("test_finite.zig");
    _ = @import("test_lists.zig");
    _ = @import("test_rows.zig");
    _ = @import("test_select.zig");
}
