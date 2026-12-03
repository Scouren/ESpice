//! The hand-written half of the built-in catalog: one selection row per
//! model of `models`, the legacy `.model` type words, and the LEVELs that
//! name a model the catalog does not build. In: nothing. Out: `rows` for
//! `descriptor.Catalog`, which refuses at compile time a model with no row,
//! a row with no model, two rows sharing a name, a letter, a module or a
//! LEVEL, and a polarity or `card_m` key the model does not declare.
//! Every fact is today's, moved here from the frontend tables that hold it
//! (at b788538d): `frontend/Circuit/spice.zig:124-144` (`letter`),
//! `:149-179` (`modules`), `:262-333` (`level_letter`, `levels`, `kinds`,
//! `absent`); `frontend/lang/model.zig:47-63` (`family` and its polarity
//! class); `frontend/lang/instance.zig:42-57` (`primitive`);
//! `frontend/Circuit/net_devices.zig:57-58` (a kind's sign), `:67-77`
//! (`polarity_key`: the first of that list the model declares), `:89-92`
//! (`type_drops_model`), `:382-384` (the VDMOS kinds), `:416-421`
//! (`card_m`). Cites ngspice src/spicelib/parser/inpdomod.c for the LEVEL
//! numbers, through spice.zig.
//!
//! Contents:
//! - `pub const rows: [88]descriptor.Select`
//! - `pub const Kind = struct`
//! - `pub const kinds: [14]Kind`
//! - `pub const Absent = struct`
//! - `pub const absent: [2]Absent`
//! - `pub fn kindOf(word: []const u8) ?*const Kind`

const std = @import("std");
const assert = std.debug.assert;
const descriptor = @import("catalog/descriptor.zig");

/// One row per model, in `models` order. A model with a name only is
/// reached through another device's card (a behavioural source's variant,
/// the S and W elements by port count, a delay or Laplace source), never by
/// a name, a letter or a LEVEL of its own. `mesa` has a family whose type
/// words are n and p and no parameter for them to write, so its row has no
/// polarity: a P-type MESA card is refused, as today. A current-controlled
/// source hides its sense pair and a mutual inductance both its ports:
/// `device.build` wires them from `core.design.Batch.refs`. A pin a card
/// may leave out, ground then (net_devices.zig `deviceNodes`), follows the
/// `pins_required` the language guide's port table names: a BJT's
/// substrate and thermal node, a MOSFET's fifth and later. VDMOS has no
/// letter or LEVEL of its own: its `card_letter` is its `kinds` word's.
pub const rows = [_]descriptor.Select{
    .{ .model = "asmesd", .family = "asmesd", .polarity = .bjt, .polarity_key = "type", .modules = &.{"asmesd"}, .pins_required = 3 },
    .{ .model = "asmesd_dio", .family = "asmesd_dio", .modules = &.{"asmesd_dio"} },
    .{ .model = "asmhemt", .family = "asmhemt", .modules = &.{"asmhemt"}, .pins_required = 4 },
    .{ .model = "b3soidd", .family = "b3soidd", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{56} },
    .{ .model = "b3soifd", .family = "b3soifd", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{55} },
    .{ .model = "bsim1", .family = "bsim1", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{4} },
    .{ .model = "bsim2", .family = "bsim2", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{5} },
    .{ .model = "bsim3", .family = "bsim3", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{ 8, 49 } },
    .{ .model = "bsim4va", .family = "bsim4", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{ 14, 54 } },
    .{ .model = "bsimbulk", .family = "bsimbulk", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{77}, .modules = &.{"bsimbulk"}, .pins_required = 4 },
    .{ .model = "bsimcmg", .family = "bsimcmg", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{72}, .modules = &.{ "bsimcmg", "bsimcmg_va" }, .pins_required = 4 },
    .{ .model = "bsimimg", .family = "bsimimg", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{78}, .modules = &.{"bsimimg"}, .pins_required = 4 },
    .{ .model = "bsimsoi_va", .family = "bsimsoi", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{ 10, 58 }, .pins_required = 4 },
    .{ .model = "bsource", .primitive = "bsource", .pins_hidden = 8, .letter = 'b' },
    .{ .model = "bsource_d", .pins_hidden = 8 },
    .{ .model = "bsource_di", .pins_hidden = 8 },
    .{ .model = "bsource_i", .pins_hidden = 8 },
    .{ .model = "capacitor", .primitive = "capacitor", .family = "capacitor", .letter = 'c' },
    .{ .model = "cccs", .primitive = "cccs", .pins_hidden = 2, .letter = 'f' },
    .{ .model = "ccvs", .primitive = "ccvs", .pins_hidden = 2, .letter = 'h' },
    .{ .model = "coupled_ltra" },
    .{ .model = "coupled_ltra3" },
    .{ .model = "coupled_ltra4" },
    .{ .model = "coupled_tlines", .letter = 'p' },
    .{ .model = "cswitch", .family = "cswitch", .letter = 'w' },
    .{ .model = "diode", .family = "diode", .letter = 'd', .level_letter = 'd', .levels = &.{ 1, 3 }, .card_m = "m" },
    .{ .model = "diode_cmc", .family = "diode_cmc", .modules = &.{"diode_cmc"} },
    .{ .model = "diode_t", .card_m = "m" },
    .{ .model = "gummel_poon", .family = "gummel_poon", .polarity = .bjt, .polarity_key = "type", .level_letter = 'q', .levels = &.{ 1, 2 }, .type_drops_model = true, .pins_required = 3 },
    .{ .model = "hfet1", .family = "hfet1", .polarity = .np, .polarity_key = "type", .level_letter = 'z', .levels = &.{5}, .card_m = "m", .type_drops_model = true },
    .{ .model = "hfet2", .family = "hfet2", .polarity = .np, .polarity_key = "type_nfet", .level_letter = 'z', .levels = &.{6}, .card_m = "m", .type_drops_model = true },
    .{ .model = "hicumL0", .family = "hicuml0", .polarity = .bjt, .polarity_key = "type", .modules = &.{"hicuml0va"}, .pins_required = 3 },
    .{ .model = "hicumL2_va", .family = "hicuml2", .polarity = .bjt, .polarity_key = "type", .level_letter = 'q', .levels = &.{8}, .modules = &.{"hicuml2va"}, .type_drops_model = true, .pins_required = 3 },
    .{ .model = "hisim2_va", .family = "hisim2", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{68} },
    .{ .model = "hisimhv_va", .family = "hisimhv", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{73}, .modules = &.{"hisimhv_va"}, .pins_required = 4 },
    .{ .model = "hisimsoi", .family = "hisimsoi", .polarity = .np, .polarity_key = "type", .modules = &.{"hisimsoi_va"}, .pins_required = 4 },
    .{ .model = "hisimsotb", .family = "hisimsotb", .polarity = .np, .polarity_key = "type", .modules = &.{"hisimsotb_va"} },
    .{ .model = "inductor", .primitive = "inductor", .family = "inductor", .letter = 'l' },
    .{ .model = "isource", .primitive = "isource", .letter = 'i' },
    .{ .model = "jfet", .family = "jfet", .polarity = .np, .polarity_key = "jtype", .level_letter = 'j', .levels = &.{1}, .type_drops_model = true },
    .{ .model = "jfet2", .family = "jfet2", .polarity = .np, .polarity_key = "jtype", .level_letter = 'j', .levels = &.{2}, .type_drops_model = true },
    .{ .model = "juncap200", .family = "juncap200", .polarity = .np, .polarity_key = "type", .level_letter = 'd', .levels = &.{6}, .modules = &.{"juncap200"} },
    .{ .model = "kinduc", .primitive = "mutual", .pins_hidden = 2, .letter = 'k' },
    .{ .model = "l_utsoi", .family = "l_utsoi", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{76}, .modules = &.{"l_utsoi"}, .pins_required = 4 },
    .{ .model = "lossy_tline", .letter = 'o' },
    .{ .model = "ltra" },
    .{ .model = "mes", .family = "mesfet", .polarity = .np, .polarity_key = "ztype", .level_letter = 'z', .levels = &.{1}, .type_drops_model = true },
    .{ .model = "mesa", .family = "mesa", .level_letter = 'z', .levels = &.{ 2, 3, 4 }, .card_m = "m", .type_drops_model = true },
    .{ .model = "mextram", .family = "mextram", .polarity = .bjt, .polarity_key = "type", .level_letter = 'q', .levels = &.{6}, .modules = &.{ "bjt505", "bjt505_va" }, .pins_required = 3 },
    .{ .model = "mextram_t", .family = "mextram_t", .polarity = .bjt, .polarity_key = "type", .modules = &.{ "bjt505t", "bjt505t_va" }, .pins_required = 3 },
    .{ .model = "mos1", .family = "mos1", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{1}, .type_drops_model = true },
    .{ .model = "mos2", .family = "mos2", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{2}, .type_drops_model = true },
    .{ .model = "mos3", .family = "mos3", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{3}, .type_drops_model = true },
    .{ .model = "mos6", .family = "mos6", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{6}, .type_drops_model = true },
    .{ .model = "mos9", .family = "mos9", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{9}, .type_drops_model = true },
    .{ .model = "mosvar", .family = "mosvar", .modules = &.{"mosvar"} },
    .{ .model = "mvsg", .family = "mvsg", .polarity = .np, .polarity_key = "type", .modules = &.{"mvsg_cmc"}, .pins_required = 4 },
    .{ .model = "psp103", .family = "psp103", .polarity = .np, .polarity_key = "type", .level_letter = 'm', .levels = &.{1040}, .modules = &.{"psp103va"} },
    .{ .model = "psp103_nqs", .family = "psp103_nqs", .polarity = .np, .polarity_key = "type", .modules = &.{"pspnqs103va"} },
    .{ .model = "psp103t", .family = "psp103_t", .polarity = .np, .polarity_key = "type", .modules = &.{"psp103tva"}, .pins_required = 4 },
    .{ .model = "psp104", .family = "psp104", .polarity = .np, .polarity_key = "type", .modules = &.{"psp104va"} },
    .{ .model = "psp104_nqs", .family = "psp104_nqs", .polarity = .np, .polarity_key = "type", .modules = &.{"pspnqs104va"} },
    .{ .model = "psp104t", .family = "psp104_t", .polarity = .np, .polarity_key = "type", .modules = &.{"psp104tva"}, .pins_required = 4 },
    .{ .model = "r2_cmc", .family = "r2_cmc", .modules = &.{"r2_cmc"} },
    .{ .model = "r3_cmc", .family = "r3_cmc", .modules = &.{"r3_cmc"} },
    .{ .model = "resistor", .primitive = "resistor", .family = "resistor", .letter = 'r' },
    .{ .model = "sparam_1" },
    .{ .model = "sparam_2" },
    .{ .model = "sparam_3" },
    .{ .model = "sparam_4" },
    .{ .model = "tline", .primitive = "tline", .letter = 't' },
    .{ .model = "txl", .family = "txl", .letter = 'y' },
    .{ .model = "vbic13_4t", .family = "vbic", .polarity = .bjt, .polarity_key = "type", .level_letter = 'q', .levels = &.{ 4, 9 }, .type_drops_model = true, .pins_required = 3 },
    .{ .model = "vccs", .primitive = "vccs", .letter = 'g' },
    .{ .model = "vccs_delay" },
    .{ .model = "vccs_laplace" },
    .{ .model = "vccs_pole" },
    .{ .model = "vcvs", .primitive = "vcvs", .letter = 'e' },
    .{ .model = "vcvs_delay" },
    .{ .model = "vcvs_laplace" },
    .{ .model = "vcvs_pole" },
    .{ .model = "vdmos", .family = "vdmos", .polarity = .np, .polarity_key = "ty", .card_m = "mj", .type_drops_model = true, .card_letter = 'm' },
    .{ .model = "vsource", .primitive = "vsource", .letter = 'v' },
    .{ .model = "vswitch", .family = "vswitch", .letter = 's' },
    .{ .model = "wline_1" },
    .{ .model = "wline_2" },
    .{ .model = "wline_3" },
    .{ .model = "wline_4" },
};

/// A legacy `.model` type word of a semiconductor letter: the letter whose
/// cards it types, the polarity it sets (+1 N, -1 P, 0 none) and, for a
/// word that names one model whatever the LEVEL, that model.
pub const Kind = struct { word: []const u8, letter: u8, sign: i8, model: []const u8 = "" };

/// The type words of the five semiconductor letters. `vdmos` is N unless
/// its card carries the `pchan` flag, which the reader turns into `vdmosp`.
pub const kinds = [_]Kind{
    .{ .word = "nmos", .letter = 'm', .sign = 1 },
    .{ .word = "pmos", .letter = 'm', .sign = -1 },
    .{ .word = "vdmos", .letter = 'm', .sign = 1, .model = "vdmos" },
    .{ .word = "vdmosn", .letter = 'm', .sign = 1, .model = "vdmos" },
    .{ .word = "vdmosp", .letter = 'm', .sign = -1, .model = "vdmos" },
    .{ .word = "npn", .letter = 'q', .sign = 1 },
    .{ .word = "pnp", .letter = 'q', .sign = -1 },
    .{ .word = "d", .letter = 'd', .sign = 0 },
    .{ .word = "njf", .letter = 'j', .sign = 1 },
    .{ .word = "pjf", .letter = 'j', .sign = -1 },
    .{ .word = "nmf", .letter = 'z', .sign = 1 },
    .{ .word = "pmf", .letter = 'z', .sign = -1 },
    .{ .word = "nhfet", .letter = 'z', .sign = 1 },
    .{ .word = "phfet", .letter = 'z', .sign = -1 },
};

/// A LEVEL the legacy tables name whose model the catalog does not build:
/// a card asking for it is refused by name instead of running another
/// device. u16: as `Select.levels`.
pub const Absent = struct { letter: u8, level: u16, name: []const u8 };

/// B3SOIPD and SOI3 have no generated model.
pub const absent = [_]Absent{
    .{ .letter = 'm', .level = 57, .name = "b3soipd" },
    .{ .letter = 'm', .level = 60, .name = "soi3" },
};

comptime {
    // A type word that names one model names it by that model's letter.
    for (kinds) |k| if (k.model.len > 0) for (rows) |r| if (std.mem.eql(u8, r.model, k.model)) {
        assert(r.letter == 0 and r.level_letter == 0 and r.card_letter == k.letter);
    };
}

/// Each type word to its index in `kinds`.
const kind_map = blk: {
    var pairs: [kinds.len]struct { []const u8, u8 } = undefined;
    for (&pairs, kinds, 0..) |*pair, kind, i| pair.* = .{ kind.word, i };
    const frozen = pairs;
    break :blk std.StaticStringMap(u8).initComptime(frozen);
};

/// Returns the row of the legacy type word `word` (lowercase), or null: a
/// Verilog-A module's name (`Catalog.byModule`) or no type at all.
pub fn kindOf(word: []const u8) ?*const Kind {
    assert(kinds.len == kind_map.keys().len);
    const at = kind_map.get(word) orelse return null;
    assert(std.mem.eql(u8, kinds[at].word, word));
    return &kinds[at];
}
