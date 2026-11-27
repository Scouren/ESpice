//! Coded diagnostics: the one row every stage appends and the one
//! catalogue of what a code means. In: nothing but a code or a byte
//! offset. Out: the row type, each code's severity and title, and the line
//! and column of an offset. Codes are never renumbered or reused; the
//! thousands digit is the stage (1 lexical, 2 syntax, 3 schema and types,
//! 4 what a statement's rules refuse, 5 elaboration, 6 binding).
//! Cites: docs/using/language.md "What is checked, and when";
//! docs/using/diagnostics.md (the published list).
//!
//! Contents:
//! - `pub const Severity = enum(u1) { err, warn }`
//! - `pub const FileId = enum(u16)`
//! - `pub const Code = enum(u16)`
//! - `pub const Info = struct { severity: Severity, title: []const u8 }`
//! - `pub const Diag = struct`
//! - `pub fn info(code: Code) Info`
//! - `pub fn hasError(rows: []const Diag) bool`
//! - `pub fn lineCol(src: []const u8, at: u32) struct { u32, u32 }`

const std = @import("std");
const assert = std.debug.assert;

/// An error fails the deck; a warning is printed and the deck reads.
pub const Severity = enum(u1) { err, warn };

/// A file of the deck, in the order the files were first read; row 0 is
/// the top file. Range: a deck reads under 65535 files.
pub const FileId = enum(u16) { top = 0, none = std.math.maxInt(u16), _ };

/// Everything a stage can say about a deck. The value is the code's
/// number, printed as `E3002` or `W1008`.
pub const Code = enum(u16) {
    // 1: lexical.
    unknown_char = 1001,
    unterminated_string = 1002,
    bad_number = 1003,
    bare_mega = 1004,
    spice_suffix = 1005,
    unknown_unit = 1006,
    spice_operator = 1007,
    farad_warning = 1008,
    percent_prefix = 1009,
    bad_escape = 1010,
    // 2: syntax.
    retired_2001 = 2001,
    unexpected = 2002,
    unclosed = 2003,
    too_deep = 2004,
    positional_after_key = 2005,
    retired_2006 = 2006,
    stray_close = 2007,
    // 3: schema and types.
    unknown_directive = 3001,
    unknown_key = 3002,
    unknown_word = 3003,
    missing_key = 3004,
    repeated_key = 3005,
    wrong_unit = 3006,
    fraction = 3007,
    wrong_kind = 3008,
    arity = 3009,
    reads_circuit = 3010,
    misplaced = 3011,
    unknown_family = 3012,
    bad_quoted_name = 3013,
    retired = 3014,
    retired_3015 = 3015,
    retired_3016 = 3016,
    duplicate_name = 3017,
    retired_3018 = 3018,
    include_site = 3019,
    meas_function = 3201,
    meas_signal = 3202,
    // 4: what a statement's rules refuse.
    retired_4001 = 4001,
    needs_earlier_argument = 4002,
    not_expressible = 4003,
    sweep_not_taken = 4004,
    meas_nested = 4201,
    // 5: elaboration.
    unknown_master = 5001,
    port_count = 5002,
    unknown_parameter = 5003,
    undefined_name = 5004,
    not_a_number = 5005,
    cyclic_parameter = 5006,
    hierarchy_too_deep = 5007,
    unknown_function = 5008,
    file_not_found = 5009,
    section_not_found = 5010,
    duplicate_section = 5011,
    include_too_deep = 5012,
    error_reached = 5013,
    bin_not_found = 5014,
    unknown_op_variable = 5015,
    unknown_node = 5016,
    conditional_name = 5017,
    design_too_large = 5018,
    // 6: binding.
    out_of_range = 6001,
    prepare_refused = 6002,
};

/// What a code means: its severity and a one-line title.
pub const Info = struct { severity: Severity, title: []const u8 };

/// One reported problem: `len` bytes at offset `at` of file `file`
/// (`len` saturates at 65535), and one more operand whose meaning the
/// code fixes (a `core.Name`, a count; 0 where it has none).
pub const Diag = struct {
    code: Code,
    file: FileId = .top,
    at: u32,
    len: u16 = 0,
    arg: u32 = 0,
};

/// The catalogue: one row per code. A code with no row fails to compile.
const table = std.EnumArray(Code, Info).init(.{
    .unknown_char = e("a character the language does not use"),
    .unterminated_string = e("a string with no closing quote on its line"),
    .bad_number = e("a number that does not read"),
    .bare_mega = e("a bare M: mega needs a unit"),
    .spice_suffix = e("a SPICE scale suffix the language does not read"),
    .unknown_unit = e("an unknown unit"),
    .spice_operator = e("a SPICE operator"),
    .farad_warning = .{ .severity = .warn, .title = "1F is one farad" },
    .percent_prefix = e("a prefix before %"),
    .bad_escape = e("a string escape other than \\\" and \\\\"),
    .retired_2001 = e("no longer reported"),
    .unexpected = e("unexpected token"),
    .unclosed = e("a bracket or block left open"),
    .too_deep = e("nested deeper than the reader reads"),
    .positional_after_key = e("a positional argument after a keyed one"),
    .retired_2006 = e("no longer reported"),
    .stray_close = e("a } with no block open"),
    .unknown_directive = e("an unknown directive"),
    .unknown_key = e("an unknown key"),
    .unknown_word = e("a word the setting does not list"),
    .missing_key = e("a required key is missing"),
    .repeated_key = e("a key given twice"),
    .wrong_unit = e("a unit that is not the slot's"),
    .fraction = e("a fraction in an integer slot"),
    .wrong_kind = e("a value of the wrong kind"),
    .arity = e("the wrong number of arguments"),
    .reads_circuit = e("reads the circuit outside a behavioural source"),
    .misplaced = e("a statement where it cannot stand"),
    .unknown_family = e("a model family or polarity the catalog does not list"),
    .bad_quoted_name = e("a quoted name with a character names may not hold"),
    .retired = e("not in the language"),
    .retired_3015 = e("no longer reported"),
    .retired_3016 = e("no longer reported"),
    .duplicate_name = e("a name used twice in one block"),
    .retired_3018 = e("no longer reported"),
    .include_site = e("the file read here has errors"),
    .meas_function = e("a measurement function the result kind does not take"),
    .meas_signal = e("a waveform where a measurement takes a value"),
    .retired_4001 = e("no longer reported"),
    .needs_earlier_argument = e("an argument that needs an earlier one"),
    .not_expressible = e("a construct the statement cannot express"),
    .sweep_not_taken = e("a sweep on a statement that takes none"),
    .meas_nested = e("a measurement inside arithmetic"),
    .unknown_master = e("a master that is no primitive, subcircuit, model or module"),
    .port_count = e("the wrong number of ports for the master"),
    .unknown_parameter = e("a parameter the device does not declare"),
    .undefined_name = e("a name nothing defines"),
    .not_a_number = e("a value that is not a real number"),
    .cyclic_parameter = e("a parameter defined through itself"),
    .hierarchy_too_deep = e("subcircuits nested deeper than 32 levels"),
    .unknown_function = e("a function nothing defines"),
    .file_not_found = e("a file that cannot be read"),
    .section_not_found = e("a library section the file does not define"),
    .duplicate_section = e("a library section defined twice"),
    .include_too_deep = e("includes nested deeper than 32 levels"),
    .error_reached = e("an .error statement was reached"),
    .bin_not_found = e("no model bin holds the instance's length and width"),
    .unknown_op_variable = e("an operating-point variable the device does not list"),
    .unknown_node = e("a node nothing connects to"),
    .conditional_name = e("a condition reads a name an .if arm defines"),
    .design_too_large = e("a hierarchy that expands to more rows than a design holds"),
    .out_of_range = e("a value the parameter's type cannot hold"),
    .prepare_refused = e("the device refused its settings or a data file"),
});

comptime {
    assert(@sizeOf(Code) == 2);
    assert(@sizeOf(FileId) == 2);
    assert(@sizeOf(Diag) == 16);
}

/// The catalogue row of `code`.
pub fn info(code: Code) Info {
    const row = table.get(code);
    assert(row.title.len != 0);
    assert(@backingInt(code) >= 1001 and @backingInt(code) < 7000);
    return row;
}

/// Whether any row is an error. O(rows).
pub fn hasError(rows: []const Diag) bool {
    assert(rows.len <= std.math.maxInt(u32));
    var found = false;
    for (rows) |d| found = found or info(d.code).severity == .err;
    assert(rows.len != 0 or !found);
    return found;
}

/// The 1-based line and column of byte `at` in `src`. O(at). Asserts
/// `at <= src.len`.
pub fn lineCol(src: []const u8, at: u32) struct { u32, u32 } {
    assert(at <= src.len);
    var line: u32 = 1;
    var start: u32 = 0;
    for (src[0..at], 0..) |c, k| if (c == '\n') {
        line += 1;
        start = @intCast(k + 1);
    };
    assert(start <= at);
    return .{ line, at - start + 1 };
}

// ---- private ----

fn e(comptime title: []const u8) Info {
    return .{ .severity = .err, .title = title };
}
