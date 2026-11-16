//! The ESPice reader's test root: every test file of this directory in
//! one binary, so one build step (`test-frontend-esp-tests`) runs them
//! and `check-frontend-esp-tests` type-checks them. In: nothing. Out:
//! nothing but the tests. Run from the repository root: one test reads
//! `docs/using/language.md` and two write under `.zig-cache/tmp`.
//!
//! Contents: one `test` block that names the ten test files.

test {
    _ = @import("lexer_test.zig");
    _ = @import("lexer_simd_test.zig");
    _ = @import("number_test.zig");
    _ = @import("expr_test.zig");
    _ = @import("schema_test.zig");
    _ = @import("fill_test.zig");
    _ = @import("rows_test.zig");
    _ = @import("statements_test.zig");
    _ = @import("regressions_test.zig");
    _ = @import("root_test.zig");
}
