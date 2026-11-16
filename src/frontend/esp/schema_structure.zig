//! Structure, parameter, file, option and state directives of the ESPice language's schema: one struct per
//! statement or call, its fields its keys. In: nothing. Out: types
//! schema.zig's `SpecOf` and the other schema files name.
//! Cites: docs/using/language.md (the statements' signatures).
//!
//! Contents:
//! - `Title`, `pos`, `place`, `Param`, `Func`, `Model`, `Subckt`, `body`,
//!   `Global`, `Connect`, `If`, `Elseif`, `Else`, `Include`, `Lib`,
//!   `Section`, `Hdl`, `Verilog`, `Load`, `Save`, `Alter`, `Option`,
//!   `Ic`, `Nodeset`, `ProbeD`, `ErrorD`

const schema = @import("schema.zig");
const runs = @import("schema_runs.zig");
const OptimizeCall = runs.OptimizeCall;
const TolCall = runs.TolCall;
const Quantity = schema.Quantity;
const Real = schema.Real;
const Int = schema.Int;
const Expr = schema.Expr;
const Flag = schema.Flag;
const String = schema.String;
const Name = schema.Name;
const Node = schema.Node;
const Probe = schema.Probe;
const List = schema.List;
const Group = schema.Group;
const Many = schema.Many;
const Either = schema.Either;
const Open = schema.Open;
const FuncDef = schema.FuncDef;
const unbounded = schema.unbounded;
const Place = schema.Place;
const Time = schema.Time;
const Volt = schema.Volt;
const Ohms = schema.Ohms;
const One = schema.One;

// ---- structure, parameters, files ----

/// `.title "text"`: the deck's title.
pub const Title = struct {
    text: String,
    pub const pos = .{"text"};
    pub const place: Place = .{ .top_file = true, .top_level = true, .once = true };
};

/// `.param a = 1V  b = a/2`: parameters; a value may be `optimize(...)`.
pub const Param = struct {
    defs: Open(Name, Either(OptimizeCall, Expr), 1, unbounded),
};

/// `.func par(a, b) = a*b/(a + b)`: one function.
pub const Func = struct {
    def: FuncDef,
    pub const pos = .{"def"};
};

/// `.model name family key=value...`: a model; a value may be
/// `tol(...)`, a list or a string.
pub const Model = struct {
    name: Name,
    family: Name,
    params: Open(Name, Either(TolCall, Either(List(Expr, 0, unbounded), Either(String, Expr))), 0, unbounded),
    pub const pos = .{ "name", "family" };
};

/// `.subckt name (ports) key=default... { ... }`: a subcircuit.
pub const Subckt = struct {
    name: Name,
    ports: Group(Node),
    params: Open(Name, Expr, 0, unbounded),
    pub const pos = .{ "name", "ports" };
    pub const body = .statements;
};

/// `.global n1 n2 ...`: nets shared through every subcircuit level.
pub const Global = struct {
    nodes: Many(Node),
    pub const pos = .{"nodes"};
};

/// `.connect a b`: joins two top-level nets.
pub const Connect = struct {
    a: Node,
    b: Node,
    pub const pos = .{ "a", "b" };
};

/// `.if cond { ... }`: keeps its block when the condition is nonzero.
pub const If = struct {
    cond: Expr,
    pub const pos = .{"cond"};
    pub const body = .statements;
};

/// `.elseif cond { ... }`: the next branch of an `.if` chain.
pub const Elseif = struct {
    cond: Expr,
    pub const pos = .{"cond"};
    pub const body = .statements;
    pub const place: Place = .{ .follows = &.{ .@"if", .elseif } };
};

/// `.else { ... }`: the last branch of an `.if` chain.
pub const Else = struct {
    pub const body = .statements;
    pub const place: Place = .{ .follows = &.{ .@"if", .elseif } };
};

/// `.include "file"`: reads a file in place.
pub const Include = struct {
    file: String,
    pub const pos = .{"file"};
};

/// `.lib "file" section`: reads one section of a library.
pub const Lib = struct {
    file: String,
    section: Name,
    pub const pos = .{ "file", "section" };
};

/// `.section name { ... }`: defines a section of a library.
pub const Section = struct {
    name: Name,
    pub const pos = .{"name"};
    pub const body = .statements;
};

/// `.hdl "model.va"`: compiles and loads a Verilog-A or Verilog module.
pub const Hdl = struct {
    file: String,
    pub const pos = .{"file"};
};

/// `.verilog "design.v"`: loads a digital Verilog design.
pub const Verilog = struct {
    file: String,
    pub const pos = .{"file"};
};

/// `.load [file=]`: reads a saved operating point.
pub const Load = struct {
    file: ?String,
};

/// `.save [type= file= level= time=]`: writes the operating point.
pub const Save = struct {
    type: ?enum(u8) { ic, nodeset },
    file: ?String,
    level: ?enum(u8) { all, top },
    time: ?Time,
};

/// `.alter { ... }`: one more run with the block's statements applied.
pub const Alter = struct {
    pub const body = .statements;
    pub const place: Place = .{ .top_file = true, .top_level = true, .only_before = &.{.alter} };
};

/// `.option key=value...`: the simulator's options.
pub const Option = struct {
    reltol: ?Real,
    abstol: ?Quantity(.current),
    vntol: ?Volt,
    chgtol: ?Real,
    gmin: ?Quantity(.conductance),
    itl1: ?Int,
    itl2: ?Int,
    itl4: ?Int,
    dv: ?Volt,
    trtol: ?Real,
    method: ?enum(u8) { trap, gear },
    maxord: ?Int,
    xmu: ?Real,
    temp: ?Quantity(.temperature),
    tnom: ?Quantity(.temperature),
    delmax: ?Time,
    tran_ceiling: ?enum(u8) { compatibility, duration },
    gshunt: ?Quantity(.conductance),
    cshunt: ?Quantity(.capacitance),
    rshunt: ?Ohms,
    scale: ?Real,
    wnflag: ?Int,
    seed: ?Int,
    sampling_method: ?enum(u8) { lhs },
    runlvl: ?Int,
    accurate: Flag,
    fast: Flag,
    em_recovery: ?Real,
    search: ?String,
    soa: Flag,
    maxwarns: ?Int,
    soalimits: ?String,
    vpi: ?String,
    emirfile: ?String,
};

/// `.ic v(n)=value ...`: the start state of a `uic` transient.
pub const Ic = struct {
    values: Open(One, Volt, 1, unbounded),
};

/// `.nodeset v(n)=value ...`: a first guess for the operating point.
pub const Nodeset = struct {
    values: Open(One, Volt, 1, unbounded),
};

/// `.probe v(out) i(Vdd) op(M1, gm) ...`: write only these vectors.
pub const ProbeD = struct {
    probes: Many(Probe(.any)),
    pub const pos = .{"probes"};
};

/// `.error "text"`: fails the deck when it is reached.
pub const ErrorD = struct {
    text: String,
    pub const pos = .{"text"};
};
