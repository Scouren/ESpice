//! `Report`: what the frontend hands the output. In: nothing (types
//! only). Out: the title, the measurements, the files the deck asks for
//! and the labels the writers need.
//! Cites: none (the contract between the frontend and the output).
//!
//! Contents:
//! - `pub const Report = struct`

const deck = @import("deck.zig");
const measure_card = @import("measure_card.zig");
const card_names = @import("query/card_names.zig");

/// Everything a writer needs besides the results. Every slice lives in
/// the arena the elaborator filled.
pub const Report = struct {
    title: []const u8 = "",
    /// `.meas` statements, in deck order, evaluated over finished results.
    measures: []const measure_card.Measure = &.{},
    /// The labels of the recorded rows: a view of `Plan.record.probe_labels`.
    probe_labels: []const []const u8 = &.{},
    /// The variant rows, for their labels and kinds: a view of
    /// `Plan.variants`.
    variants: deck.Variants = .{},
    /// `.option temp`, °C, when given: a copy of `Plan.defaults.temp_c`.
    temp_c: ?f64 = null,
    /// `.option soa`: the limits each accepted point is held to, read by
    /// the writers once the results exist. Its one home.
    soa: deck.Soa = .{},
    /// `.save`, when the deck has one.
    save_op: ?deck.SaveOp = null,
    /// `.stim` statements, in deck order.
    stims: []const deck.Stim = &.{},
    /// `.option em_recovery`; 1 when unset.
    em_recovery: f64 = 1,
    /// `.option emirfile`: null without one, "" for the default name.
    emir_file: ?[]const u8 = null,
    /// Each instance's name and model name, per device type.
    card_names: card_names.CardNames = .empty,
    card_models: card_names.CardNames = .empty,
};
