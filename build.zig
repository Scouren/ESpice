const std = @import("std");
const gompute_build = @import("gompute");
const Build = std.Build;
const Module = Build.Module;
const Import = Module.Import;
const Compile = Build.Step.Compile;

pub fn build(b: *Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.lang.Optimize, "optimize", "Prioritize performance, safety, or binary size") orelse .fast;
    const debug_info = b.option(bool, "debug-info", "Emit DWARF in Release builds (slow: ~3x LLVM time)") orelse false;
    const gpu_kernels = b.option(bool, "gpu", "Compile the GPU device kernels (default true)") orelse true;
    const cuda_arch = b.option([]const u8, "cuda-arch", "CUDA arch (sm_75, ...), `auto` to probe the build machine, `none` to omit") orelse "auto";
    const hip_arch = b.option([]const u8, "hip-arch", "HIP arch (gfx1100, ...), `none` to omit") orelse "gfx1100";
    const gpu_lanes = b.option(bool, "gpu-lanes", "Also compile the GPU lane kernels (phase 4; default true, ~2x ptxas time)") orelse true;
    const use_llvm = optimize != .debug;

    const gompute = b.dependency("gompute", .{});
    const vera = b.dependency("vera", .{ .target = target, .optimize = optimize });
    const vera_exe = b.dependency("vera", .{ .target = b.graph.host, .optimize = .fast }).artifact("vera");
    const contract: Import = .{ .name = "contract", .module = vera.module("contract") };

    // The runtime .hdl loader rebuilds src/device/eval.zig against these roots
    // (src/device/Library.zig). What ships names them absolutely; test roots
    // name them under the build root, where every test runs, so a test binary
    // is the same bytes in every worktree and the shared cache serves them all.
    const ship_paths = b.addOptions();
    const test_paths = b.addOptions();
    for ([_]struct { []const u8, *Build, []const u8 }{
        .{ "contract_path", vera.builder, "lib/contract.zig" },
        .{ "dyn_path", b, "src/device/eval.zig" },
        .{ "device_abi_path", b, "src/device/abi.zig" },
        .{ "core_path", b, "src/core/root.zig" },
        .{ "gompute_path", gompute.builder, "src/root.zig" },
    }) |root| {
        const abs = pathFromRoot(b, root[1], root[2]);
        ship_paths.addOption([]const u8, root[0], abs);
        test_paths.addOption([]const u8, root[0], underBuildRoot(b, abs));
    }
    const hdl_paths: HdlPaths = .{ .ship = ship_paths.createModule(), .tests = test_paths.createModule() };
    // Path-free: every worktree compiles the modules importing it alike.
    const bopts = b.addOptions();
    bopts.addOption(bool, "certify", b.option(bool, "certify", "Certify every converged Newton point against its KCL residual") orelse false);
    bopts.addOption(bool, "lu_instrument", b.option(bool, "lu-instrument", "Compile the LU census (ZP_LU_STATS) and the device-LU bench (ESPICE_GPU_LU_BENCH)") orelse false);
    const bo = bopts.createModule();
    // Its own module, so a new VerA commit recompiles main.zig alone.
    const vera_build = b.addOptions();
    vera_build.addOption([]const u8, "commit", veraCommit(b, vera.builder));

    const M: Cfg = .{
        .b = b,
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug and !debug_info,
        .use_llvm = use_llvm,
        .gpu_kernels = gpu_kernels,
    };

    const models = discoverModels(b);
    const contract_files = contractFiles(b, vera.builder);
    const gen = b.allocator.alloc(Build.LazyPath, models.len) catch @panic("OOM");
    for (models, gen) |m, *out| {
        const run = b.addRunArtifact(vera_exe);
        run.addArg(b.fmt("--expect-module={s}", .{m.module}));
        if (m.hdl == .verilog_a) {
            run.addArgs(&.{ "--emit-zig", "--allow=W0650", "--allow=W0651", "--allow=W0850", "--color=never", "--check", "--display=drop" });
            if (escape_models.has(m.name)) run.addArg("--allow=W0149");
            run.addArgs(&.{ "--zig", b.graph.zig_exe, "--contract" });
            run.addFileArg(vera.path("lib/contract.zig"));
            for (contract_files) |f| run.addFileInput(f);
        }
        if (m.include) |inc| {
            run.addArg("-I");
            run.addDirectoryArg(b.path("models"));
            run.addFileInput(b.path(b.fmt("models/{s}", .{inc})));
        }
        for (m.inc_dirs) |dir| {
            run.addArg("-I");
            run.addDirectoryArg(dir);
        }
        run.addArg("-o");
        out.* = run.addOutputFileArg2(b.fmt("{s}.zig", .{m.name}), .{});
        // VerA compiles Verilog-AMS as VAMS-2023 only; an older keyword set
        // comes from `begin_keywords (LRM §10.6) around the unedited source,
        // found through its own directory (`inc_dirs[0]`).
        run.addFileArg(if (m.std) |spec| b.addWriteFiles().add(b.fmt("{s}_std.va", .{m.name}), b.fmt(
            "`begin_keywords \"{s}\"\n`include \"{s}\"\n`end_keywords\n",
            .{ spec, std.fs.path.basename(m.file) },
        )) else m.src);
    }

    const g = graph(M, vera, gompute.module("gompute"), models, gen, bo, hdl_paths);
    const exe = b.addExecutable(.{
        .name = "espice",
        .use_llvm = use_llvm,
        .use_lld = use_llvm and !target.result.os.tag.isDarwin(),
        .root_module = M.make(b.path("src/main.zig"), &.{
            .{ .name = "espice", .module = g.ship.espice },
            .{ .name = "vera_vpi", .module = vera.module("vpi") },
            .{ .name = "fastvaf", .module = vera.module("vera") },
            contract,
            .{ .name = "vera_build", .module = vera_build.createModule() },
        }),
    });
    exe.root_module.link_libc = true;
    exe.rdynamic = true; // dlopen'd VPI apps resolve vpi_* against the exe
    // Zig's Mach-O linker dead-strips an executable's unreferenced exports
    // despite rdynamic, so the VPI apps found no vpi_* on macOS.
    if (target.result.os.tag.isDarwin()) exe.link_gc_sections = false;
    for (g.objs) |o| exe.root_module.addObject(o);
    b.installArtifact(exe);
    for ([_]struct { Build.LazyPath, []const u8 }{
        .{ b.path("src/core"), "core" },
        .{ b.path("src/device"), "device" },
        .{ gompute.path("src"), "gompute" },
        .{ vera.path("lib"), "vera/lib" },
    }) |dir| b.installDirectory(.{
        .source_dir = dir[0],
        .install_dir = .prefix,
        .install_subdir = b.fmt("share/espice/{s}", .{dir[1]}),
        .include_extensions = &.{".zig"},
    });

    var roots: std.ArrayList(gompute_build.KernelRoot) = .empty;
    const lane_opts = b.addOptions();
    lane_opts.addOption(bool, "enabled", gpu_lanes);
    const lane_options: Import = .{ .name = "lane_options", .module = lane_opts.createModule() };
    for (models, g.kernel_models) |m, one| {
        if (!gpu_kernels or gpu_host_only.has(m.name)) continue;
        const imports = b.allocator.dupe(Import, &.{ .{ .name = "models", .module = one }, g.kernel_contract, g.kernel_abi, lane_options }) catch @panic("OOM");
        roots.append(b.allocator, .{
            .name = m.name,
            .root = b.path("src/device/eval.zig"),
            .imports = &deviceKernelImports,
            .imports_ctx = @ptrCast(imports.ptr),
            .heavy = m.heavy,
        }) catch @panic("OOM");
    }
    roots.append(b.allocator, .{ .name = "lu", .root = b.path("src/solver/lu_device.zig") }) catch @panic("OOM");
    // The lane root runs `.meas` passes on the device (06 6.8) from the file
    // measure.zig shares with it.
    const lane_scan = b.allocator.dupe(Import, &.{.{ .name = "measure_scan", .module = b.createModule(.{ .root_source_file = b.path("src/output/measure/passes.zig"), .strip = true }) }}) catch @panic("OOM");
    if (gpu_lanes) roots.append(b.allocator, .{ .name = "lane", .root = b.path("src/solver/lane_device.zig"), .imports = &laneKernelImports, .imports_ctx = @ptrCast(lane_scan.ptr) }) catch @panic("OOM");
    gompute_build.emitKernels(b, gompute, exe, .{
        .kernel_roots = roots.items,
        .heavy_lanes = 2,
        .target = target,
        // -Dgpu=false disables solver kernels as well as model kernels.
        // Gompute embeds SASS for the target whenever ptxas and fatbinary
        // are on PATH (the default shell); `.#ci` builds keep PTX only.
        .cuda = if (gpu_kernels) gpuArch(cuda_arch) else .{ .enabled = false },
        .hip = if (gpu_kernels) gpuArch(hip_arch) else .{ .enabled = false },
        .optimize = if (optimize == .debug) .fast else optimize,
    });
    const kernels = exe.root_module.import_table.get("gompute_kernels").?;
    for ([_]*Module{ g.ship.analysis, g.tests.analysis }) |analysis| analysis.addImport("gompute_kernels", kernels);

    // Compile the coupled-line state kernels on CPU-only CI runners too.
    // LLVM's AMDGPU frame lowering has failed here even when host tests pass.
    const test_step = b.step("test", "Run every suite, the codegen probes and the SPICE corpus; `-- --backend cuda --jobs 1` runs the corpus on the GPU");
    const parts: Parts = .{ .only = b.option([]const u8, "test-roots", "Build and run only these parts of `test`, comma-separated (default all): " ++ Parts.list) };
    parts.validate();
    const hip_probe_target = b.resolveTargetQuery(std.Target.Query.parse(.{
        .arch_os_abi = "amdgcn-amdhsa",
        .cpu_features = "gfx1100+trap_handler",
    }) catch unreachable);
    const hip_probe_lanes = b.addOptions();
    hip_probe_lanes.addOption(bool, "enabled", true);
    var previous_hip_probe: ?*Compile = null;
    for (models, g.kernel_models) |m, one| {
        if (!std.mem.eql(u8, m.name, "coupled_ltra") and
            !std.mem.eql(u8, m.name, "coupled_ltra3") and
            !std.mem.eql(u8, m.name, "coupled_ltra4")) continue;
        const probe = b.addObject(.{
            .name = b.fmt("hip_codegen_{s}", .{m.name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/device/eval.zig"),
                .target = hip_probe_target,
                .optimize = .fast,
                .strip = true,
                .imports = &.{
                    .{ .name = "gompute", .module = gompute.module("gompute_device") },
                    .{ .name = "models", .module = one },
                    g.kernel_contract,
                    g.kernel_abi,
                    .{ .name = "lane_options", .module = hip_probe_lanes.createModule() },
                },
            }),
        });
        _ = probe.getEmittedBin(); // Type-checking or IR emission alone misses the LLVM abort.
        const symbols = b.addCheckFile(probe.getEmittedLlvmIr(), .{ .expected_matches = &.{
            b.fmt("define amdgpu_kernel void @arp_lim_{s}(", .{m.name}),
            b.fmt("define amdgpu_kernel void @arp_llim_{s}(", .{m.name}),
        } });
        if (previous_hip_probe) |previous| probe.step.dependOn(&previous.step);
        previous_hip_probe = probe;
        parts.add(test_step, "probes", &symbols.step);
    }

    const wasm = target.result.cpu.arch.isWasm();
    const espice_h = b.addTranslateC(.{ .root_source_file = b.path("include/espice.h"), .target = target, .optimize = optimize, .link_libc = !wasm }).createModule();
    const c_api_mod = M.make(b.path("src/c_api.zig"), &.{
        .{ .name = "espice", .module = g.ship.espice },
        .{ .name = "espice_h", .module = espice_h },
        .{ .name = "core", .module = g.core },
    });
    c_api_mod.link_libc = !wasm;
    for (g.objs) |o| c_api_mod.addObject(o);
    // The C API with its device objects, for tools/playground's espice.wasm.
    b.modules.put(b.allocator, "c_api", c_api_mod) catch @panic("OOM");
    const c_api_lib = b.addLibrary(.{ .name = "espice", .linkage = .static, .root_module = c_api_mod, .use_llvm = exe.use_llvm, .use_lld = exe.use_lld });
    // Installed as files, not with `installArtifact`, so that a dependent's
    // `artifact("espice")` names the CLI alone.
    b.getInstallStep().dependOn(&b.addInstallLibFile(c_api_lib.getEmittedBin(), c_api_lib.out_filename).step);
    b.getInstallStep().dependOn(&b.addInstallHeaderFile(b.path("include/espice.h"), "espice.h").step);
    c_api_lib.installHeader(b.path("include/espice.h"), "espice.h");
    b.addNamedLazyPath("libespice", c_api_lib.getEmittedBin());

    const c_example_mod = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    c_example_mod.addCSourceFile(.{ .file = b.path("docs/embed/host.c") });
    c_example_mod.addIncludePath(b.path("include"));
    c_example_mod.linkLibrary(c_api_lib);
    const c_example = b.addExecutable(.{ .name = "c-example", .root_module = c_example_mod });
    parts.add(test_step, "c_example", &b.addRunArtifact(c_example).step); // the docs' C API example keeps working
    const t: HostTest = .{
        .b = b,
        .exe = exe,
        .objs = g.objs,
        .check = b.step("check", "Type-check every test root without emitting binaries (pre-commit; one root: check-<root>)"),
        .filters = if (b.option([]const u8, "test-filter", "Run unit tests whose names contain this text")) |filter| &.{filter} else &.{},
    };
    // Test roots over `espice` get the build-root `.hdl` paths (HdlPaths).
    const tests_espice: Import = .{ .name = "espice", .module = g.tests.espice };
    const test_data = treeFiles(b, &test_data_dirs);

    const c_api_test_mod = M.make(b.path("src/tests/c_api.zig"), &.{.{ .name = "espice_h", .module = espice_h }});
    c_api_test_mod.link_libc = true;
    c_api_test_mod.linkLibrary(c_api_lib);
    const run_c_api_tests = t.run(c_api_test_mod, &.{}, false);
    setTestEnv(b, run_c_api_tests, "ZIG", b.graph.zig_exe);
    for (test_data) |f| run_c_api_tests.addFileInput(f);
    const run_c_api_unit_tests = t.run(c_api_mod, &.{tests_espice}, false);
    const run_espice_tests = t.run(M.make(b.path("src/tests/espice.zig"), &.{ tests_espice, .{ .name = "core", .module = g.core }, .{ .name = "analysis", .module = g.tests.analysis } }), &.{}, true);
    setTestEnv(b, run_espice_tests, "ZIG", b.graph.zig_exe);
    for (test_data) |f| run_espice_tests.addFileInput(f);

    const limiter_gen = b.addRunArtifact(vera_exe);
    limiter_gen.addArgs(&.{ "--emit-zig", "--allow=W0650", "-o" });
    const limiter_source = limiter_gen.addOutputFileArg2("va_limit_state.zig", .{});
    limiter_gen.addFileArg(b.path("tests/conformance/tests/netlist/hdl/veriloga_limit.assets/va_limit_state.va"));
    const crawl_gen = b.addRunArtifact(vera_exe);
    crawl_gen.addArgs(&.{ "--emit-zig", "--allow=W0650", "-o" });
    const crawl_source = crawl_gen.addOutputFileArg2("va_gmin_crawl.zig", .{});
    crawl_gen.addFileArg(b.path("src/analysis/tests/integration.assets/va_gmin_crawl.va"));

    // A separate object on purpose: error ordinals differ between compilations.
    const error_object_mod = M.make(b.path("src/device/tests/device_errors_object.zig"), &.{
        .{ .name = "device_eval", .module = g.eval },
        .{ .name = "device_abi", .module = g.abi },
        contract,
    });
    error_object_mod.link_libc = true;
    const error_tests_mod = M.make(b.path("src/device/tests/device_errors.zig"), &.{.{ .name = "device_abi", .module = g.abi }});
    error_tests_mod.addObject(b.addObject(.{ .name = "device_errors", .root_module = error_object_mod, .use_llvm = use_llvm }));

    // src/device/tests/catalog.zig reads models/*.va for their aliases.
    const run_device_tests = t.run(g.tests.device, &.{}, true);
    for (treeFiles(b, &.{"models"})) |f| run_device_tests.addFileInput(f);
    // main.zig's version test reads build.zig.zon.
    const run_exe_tests = t.run(exe.root_module, &.{tests_espice}, false);
    run_exe_tests.addFileInput(b.path("build.zig.zon"));

    // The ESPice language front end (src/frontend/lang.zig), its own root
    // so `check-frontend-lang` type-checks it alone; its spec-page and
    // catalogue tests read those pages at run time.
    const run_lang_tests = t.run(M.make(b.path("src/frontend/lang.zig"), &.{.{ .name = "core", .module = g.core }}), &.{}, false);
    run_lang_tests.addFileInput(b.path("docs/using/language.md"));
    run_lang_tests.addFileInput(b.path("docs/using/diagnostics.md"));
    run_lang_tests.addFileInput(b.path("docs/using/reference.md"));
    run_lang_tests.addFileInput(b.path("src/frontend/Circuit/spice.zig"));

    // The ESPice reader (src/frontend/esp): its nine test files through
    // one root. Its guide test reads the language page at run time.
    const run_esp_tests = t.run(M.make(b.path("src/frontend/esp/tests.zig"), &.{.{ .name = "core", .module = g.core }}), &.{}, false);
    run_esp_tests.addFileInput(b.path("docs/using/language.md"));

    // The elaborator (src/frontend/elab) over the reader: one root beside
    // both, because a file of elab/ imports the reader's by path. Its
    // twin tests read tests/lang/examples at run time.
    const run_elab_tests = t.run(M.make(b.path("src/frontend/elab_tests.zig"), &.{.{ .name = "core", .module = g.core }}), &.{}, false);
    for (treeFiles(b, &.{"tests/lang/examples"})) |f| run_elab_tests.addFileInput(f);

    for ([_]struct { []const u8, *Build.Step.Run }{
        .{ "espice", run_espice_tests },
        .{ "c_api", run_c_api_tests },
        .{ "c_api", run_c_api_unit_tests },
        .{ "exe", run_exe_tests },
        .{ "netlist", t.run(g.netlist, &.{}, false) },
        .{ "wfit", t.run(g.wfit, &.{}, false) },
        .{ "lang", run_lang_tests },
        .{ "esp", run_esp_tests },
        .{ "elab", run_elab_tests },
        .{ "frontend", t.run(g.tests.frontend, &.{.{ .name = "build_options", .module = bo }}, true) },
        // spice.zig and Circuit.zig's own tests live only in the builder module.
        .{ "builder", t.run(g.tests.builder, &.{}, true) },
        .{ "analysis", t.run(g.tests.analysis, &.{
            .{ .name = "builder", .module = g.tests.builder },
            .{ .name = "limiter_device", .module = M.make(limiter_source, &.{contract}) },
            .{ .name = "crawl_device", .module = M.make(crawl_source, &.{contract}) },
            contract,
            .{ .name = "models", .module = g.models },
            .{ .name = "device_eval", .module = g.eval },
        }, true) },
        .{ "core", t.run(g.core, &.{}, false) },
        .{ "solver", t.run(g.solver, &.{}, false) },
        .{ "output", t.run(g.output, &.{}, false) },
        .{ "measure", t.run(g.measure, &.{}, false) },
        .{ "device", run_device_tests },
        .{ "abi", t.run(g.abi, &.{}, false) },
        .{ "eval", t.run(M.make(b.path("src/device/tests/eval.zig"), &.{
            .{ .name = "device_eval", .module = g.eval },
            contract,
            .{ .name = "models", .module = g.models },
        }), &.{}, true) },
        .{ "math_agree", t.run(M.make(b.path("src/device/tests/math_agree.zig"), &.{ contract, .{ .name = "gompute", .module = gompute.module("gompute") } }), &.{}, false) },
        .{ "errors", t.run(error_tests_mod, &.{}, false) },
        // The device catalog: its leaf tests (std and core only), and its
        // selection table against the frontend's legacy one (spice.zig).
        .{ "catalog", t.run(M.make(b.path("src/device/catalog/tests.zig"), &.{.{ .name = "core", .module = g.core }}), &.{}, false) },
        .{ "select_agree", t.run(M.make(b.path("src/device/tests/select_agree.zig"), &.{
            .{ .name = "device", .module = g.tests.device },
            .{ .name = "spice", .module = M.make(b.path("src/frontend/Circuit/spice.zig"), &.{.{ .name = "device", .module = g.tests.device }}) },
        }), &.{}, true) },
        .{ "ltra_ac", t.run(M.make(b.path("models/ltra_ac.zig"), &.{}), &.{}, false) },
    }) |r| parts.add(test_step, r[0], &r[1].step);

    const vpi_fixture = b.addLibrary(.{
        .name = "vpi_gain",
        .linkage = .dynamic,
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    vpi_fixture.root_module.addCSourceFile(.{ .file = b.path("tests/conformance/tests/netlist/hdl/veriloga_vpi_app.assets/vpi_gain.c"), .flags = &.{ "-std=c11", "-Wall", "-Werror" } });
    vpi_fixture.root_module.addIncludePath(vera.path("src/vpi"));
    vpi_fixture.linker_allow_shlib_undefined = true;
    const correctness = b.addExecutable(.{
        .name = "test-correctness",
        .root_module = M.make(b.path("tests/test_correctness.zig"), &.{.{ .name = "fixture_catalog", .module = @import("tests/fixture_catalog.zig").create(b) }}),
    });
    const run_harness_tests = t.run(correctness.root_module, &.{}, false);
    run_harness_tests.setCwd(b.path("."));
    for (test_data) |f| run_harness_tests.addFileInput(f);

    // `-Dperf=c1,c7` runs the corpus with those levers on (`core.perf`),
    // through the same variable a user sets, so the binary is the one a
    // plain run tests. The runner sets it, and ZIG, in each espice child:
    // as arguments neither clones this build's environment into the step
    // (setTestEnv says why that matters).
    const perf_levers = b.option([]const u8, "perf", "Run the corpus with these levers on (ESPICE_PERF: a comma list, or `all`)");
    const runner_flags = if (perf_levers) |l| b.dupeStrings(&.{ "--zig", b.graph.zig_exe, "--perf", l }) else b.dupeStrings(&.{ "--zig", b.graph.zig_exe });
    const run_correctness = corpus(b, correctness, exe, vpi_fixture, runner_flags);
    run_correctness.step.dependOn(&run_harness_tests.step);
    parts.add(test_step, "corpus", &run_correctness.step);

    const run_metamorphic = corpus(b, correctness, exe, vpi_fixture, std.mem.concat(b.allocator, []const u8, &.{ runner_flags, &.{"--metamorphic"} }) catch @panic("OOM"));
    run_metamorphic.step.dependOn(&run_harness_tests.step);
    parts.add(test_step, "metamorphic", &run_metamorphic.step);

    // The edit loop's two halves of `install` and `test`: the exe alone skips
    // libespice.a (a second whole-engine LLVM module), and the corpus alone
    // skips the ~115 unit roots and the codegen and HIP probes.
    b.step("exe", "Install the espice CLI alone, without libespice.a").dependOn(&b.addInstallArtifact(exe, .{}).step);
    const corpus_step = b.step("corpus", "Run the SPICE corpus (correctness and metamorphic) alone; `-- --filter PREFIX`");
    corpus_step.dependOn(&run_correctness.step);
    corpus_step.dependOn(&run_metamorphic.step);

    {
        var P = M;
        P.target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .linux, .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 } });
        P.optimize = .fast;
        P.strip = false;
        const pg = graph(P, b.dependency("vera", .{ .target = P.target, .optimize = P.optimize }), gompute.module("gompute"), models, gen, bo, hdl_paths);
        const core: Import = .{ .name = "core", .module = pg.core };
        const probe = b.addObject(.{ .name = "codegen-probe", .root_module = P.make(b.path("tests/codegen.zig"), &.{
            .{ .name = "device_eval", .module = pg.eval },
            .{ .name = "models", .module = pg.models },
            .{ .name = "solver", .module = pg.solver },
            .{ .name = "integrator", .module = P.make(b.path("src/analysis/tran/integrator.zig"), &.{core}) },
            core,
        }) });
        const residue = b.addSystemCommand(&.{"python3"});
        residue.addFileArg(b.path("tools/asm_probe.py"));
        residue.addFileArg(probe.getEmittedAsm());
        residue.addArgs(&.{ "gen_dual_mul=hand_dual_mul", "gen_batch_of=hand_batch_of", "gen_engine_solve=hand_engine_solve", "gen_hook_trap_assemble=hand_hook_trap_assemble", "gen_hook_step_assemble=hand_hook_step_assemble", "gen_hook_diag_at=hand_hook_diag_at", "gen_num_dot=hand_num_dot", "gen_num_sum=hand_num_sum", "gen_num_norminf=hand_num_norminf", "gen_lanes_splat=hand_lanes_splat", "gen_lanes_any=hand_lanes_any", "gen_lanes_all=hand_lanes_all", "gen_lanes_select=hand_lanes_select", "gen_lanes_cmp=hand_lanes_cmp", "gen_lanes_either=hand_lanes_either", "gen_lanes_lane=hand_lanes_lane", "gen_lanes_each=hand_lanes_each", "gen_newton=hand_newton", "gen_update_and_norm=hand_update_and_norm", "gen_publish_sim=hand_publish_sim" });
        parts.add(test_step, "probes", &residue.step);
    }

    const bench_runner = b.addExecutable(.{ .name = "bench-runner", .root_module = M.make(b.path("tests/benchmark/runner.zig"), &.{}) });
    parts.add(test_step, "bench", &t.run(bench_runner.root_module, &.{}, false).step);
    // Every open-source simulator on PATH (a missing one drops out); --fixtures DIR for another deck set.
    const bench = corpus(b, bench_runner, exe, null, &.{ "tests/conformance/tests/netlist", "--ngspice", "auto", "--vacask", "auto", "--xyce", "auto" });
    bench.setEnvironmentVariable("ZIG", b.graph.zig_exe); // it always reruns (inherited stdio), so the cloned environment costs no hit
    b.step("bench", "Time and compare ESPice against ngspice, VACASK and Xyce (nix develop .#benchmarking)").dependOn(&bench.step);

    // The reader's golden (compiler-construction rule 9): `nldump --out FILE (--list FILE | DECK...)`
    // hashes the reader's output per deck; `--reps N` times the parse.
    const nldump = b.addExecutable(.{ .name = "nldump", .root_module = M.make(b.path("tools/nldump.zig"), &.{ .{ .name = "core", .module = g.core }, .{ .name = "netlist", .module = g.netlist } }), .use_llvm = use_llvm });
    b.step("nldump", "Install nldump, the reader's golden: one hash of the parsed netlist per deck").dependOn(&b.addInstallArtifact(nldump, .{}).step);

    // The golden of binding and planning, and the oracle that compares two
    // input texts for one circuit (TESTING.md): `prepdump DECK...` prints
    // one row per deck, the full and the semantic hash of its bound
    // circuit, plan, report and unreached rows. Test-root `.hdl` paths
    // (HdlPaths), so it runs from the build root and is the same bytes in
    // every worktree. `zig build goldens` runs it over the corpus, one
    // process per deck (tools/golden.sh), and reruns when it or a corpus
    // file changes; the `.hdl` loader's build cache under /tmp is the one
    // undeclared thing it reads and writes.
    const prepdump_imports = [_]Import{
        .{ .name = "core", .module = g.core },
        .{ .name = "netlist", .module = g.netlist },
        .{ .name = "frontend", .module = g.tests.frontend },
    };
    // Its leaves have tests of their own, without the device objects.
    for ([_]*Build.Step.Run{
        t.run(M.make(b.path("tools/flat_name.zig"), &.{}), &.{}, false),
        t.run(M.make(b.path("tools/prepdump_text.zig"), &.{}), &.{}, false),
        t.run(M.make(b.path("tools/prepdump_value.zig"), prepdump_imports[0..1]), &.{}, false),
    }) |r| parts.add(test_step, "tools", &r.step);
    const prepdump_mod = M.make(b.path("tools/prepdump.zig"), &prepdump_imports);
    prepdump_mod.link_libc = true;
    for (g.objs) |o| prepdump_mod.addObject(o);
    const prepdump = b.addExecutable(.{ .name = "prepdump", .root_module = prepdump_mod, .use_llvm = exe.use_llvm, .use_lld = exe.use_lld });
    b.step("prepdump", "Install prepdump: the hashes of a deck's bound circuit, plan, report and unreached rows").dependOn(&b.addInstallArtifact(prepdump, .{}).step);
    // Type-checked alone and without a binary, as a test root is (`check-<root>`).
    const prepdump_check_mod = M.make(b.path("tools/prepdump.zig"), &prepdump_imports);
    prepdump_check_mod.link_libc = true;
    const prepdump_check = b.addExecutable(.{ .name = "check", .root_module = prepdump_check_mod, .use_llvm = false });
    t.check.dependOn(&prepdump_check.step);
    b.step("check-tools-prepdump", "Type-check tools/prepdump.zig alone (the edit loop)").dependOn(&prepdump_check.step);
    const goldens = b.addSystemCommand(&.{"bash"});
    goldens.setCwd(b.path("."));
    goldens.addFileArg(b.path("tools/golden.sh"));
    goldens.addArgs(&.{ "run", "--zig", b.graph.zig_exe });
    goldens.addArtifactArg2(prepdump, .{});
    goldens.addArg("tests/conformance/tests/netlist");
    for (test_data) |f| goldens.addFileInput(f);
    const goldens_step = b.step("goldens", "Write zig-out/golden/golden-{bound,plan,report,rows}.tsv: prepdump over the SPICE corpus");
    for ([_][]const u8{ "bound", "plan", "report", "rows" }) |dump| {
        const file = goldens.addOutputFileArg2(b.fmt("golden-{s}.tsv", .{dump}), .{});
        goldens_step.dependOn(&b.addInstallFile(file, b.fmt("golden/golden-{s}.tsv", .{dump})).step);
    }

    checkModuleGraph(b, exe.root_module);
    checkModuleGraph(b, c_api_mod);
}

const Cfg = struct {
    b: *Build,
    target: Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    strip: bool,
    use_llvm: ?bool,
    /// `-Dgpu`: device kernels are compiled in, so host device objects build
    /// their Model rows in the kernels' layout (no Debug `su_ok`).
    gpu_kernels: bool = false,

    fn make(self: Cfg, root: Build.LazyPath, imports: []const Import) *Module {
        const mod = self.b.createModule(.{
            .root_source_file = root,
            .target = self.target,
            .optimize = self.optimize,
            .strip = self.strip,
            .imports = imports,
        });
        return mod;
    }
};

const Graph = struct {
    core: *Module,
    abi: *Module,
    eval: *Module,
    models: *Module,
    /// Target-less twins of the device models, `contract` and `abi` for the GPU kernel
    /// roots: each kernel compile inherits its root's GPU target. A pinned -Dtarget on the
    /// host modules would compile them as host code inside the amdgcn/nvptx object.
    kernel_models: []*Module,
    kernel_contract: Import,
    kernel_abi: Import,
    objs: []*Compile,
    solver: *Module,
    netlist: *Module,
    wfit: *Module,
    output: *Module,
    measure: *Module,
    /// What ships: the `.hdl` roots by absolute path.
    ship: Upper,
    /// What test roots import: the `.hdl` roots under the build root.
    tests: Upper,
};

/// The `.hdl` loader's source roots, as `device`'s `build_options`
/// (src/device/Library.zig). Absolute in what ships, which runs anywhere;
/// relative to the build root in test roots, which run there, so a test root
/// compiles to the same bytes in every worktree.
const HdlPaths = struct { ship: *Module, tests: *Module };

/// The modules over `device`, built once per `HdlPaths` module. Every
/// module below them is shared, so the device objects compile once.
const Upper = struct {
    device: *Module,
    analysis: *Module,
    builder: *Module,
    frontend: *Module,
    espice: *Module,
};

/// The simulator's module graph for one target. Each `analysis` still needs `gompute_kernels`.
fn graph(c: Cfg, vera: *Build.Dependency, gompute: *Module, models: []const Model, gen: []const Build.LazyPath, bo: *Module, hdl_paths: HdlPaths) Graph {
    const b = c.b;
    // Host device code follows -Ddebug-info: the exe's LLVM module imports the
    // models, and a stripped model inlined into an unstripped caller segfaults
    // Zig 0.18.0-dev.349 while emitting DWARF. The kernel twins (`kmake`) stay
    // stripped (DWARF on generated models crashed NVPTX).
    const contract: Import = .{ .name = "contract", .module = vera.module("contract") };
    const gomp: Import = .{ .name = "gompute", .module = gompute };
    // emitKernels mutates the public Gompute module to import all GPU blobs.
    // Standalone CPU objects only use its math and host no-ops. Keep their
    // import graph free of artifacts so changing any kernel, GPU architecture
    // or lane option cannot invalidate every host model (or wait on ptxas).
    const object_gomp: Import = .{ .name = "gompute", .module = b.createModule(.{
        .root_source_file = gompute.root_source_file,
        .target = gompute.resolved_target,
        .optimize = gompute.optimize,
        .strip = gompute.strip,
        .single_threaded = gompute.single_threaded,
    }) };
    const build_options: Import = .{ .name = "build_options", .module = bo };
    const core: Import = .{ .name = "core", .module = c.make(b.path("src/core/root.zig"), &.{}) };
    const abi: Import = .{ .name = "device_abi", .module = c.make(b.path("src/device/abi.zig"), &.{ contract, core }) };
    // Device objects see only core's ids leaf (GROUND, DeviceType): an edit elsewhere in core
    // must not recompile every model. abi's own tests still get the full core.
    const abi_dev = c.make(b.path("src/device/abi.zig"), &.{ contract, .{ .name = "core", .module = c.make(b.path("src/core/ids.zig"), &.{}) } });
    // Zig 0.18's std.Io.Threaded does not compile for wasm32-wasi with libc
    // (Environ and PATH_MAX); without it, it takes the WASI syscall path.
    const libc = !c.target.result.cpu.arch.isWasm();
    const eval = c.make(b.path("src/device/eval.zig"), &.{ contract, gomp, abi });
    eval.link_libc = libc;

    var agg: std.ArrayList(u8) = .empty;
    const dev_mods = b.allocator.alloc(*Module, models.len) catch @panic("OOM");
    const kernel_models = b.allocator.alloc(*Module, models.len) catch @panic("OOM");
    const kmake = struct {
        fn f(owner: *Build, root: Build.LazyPath, imports: []const Import) *Module {
            return owner.createModule(.{ .root_source_file = root, .strip = true, .imports = imports });
        }
    }.f;
    const k_contract: Import = .{ .name = "contract", .module = kmake(b, vera.module("contract").root_source_file.?, &.{}) };
    const k_abi: Import = .{ .name = "device_abi", .module = kmake(b, b.path("src/device/abi.zig"), &.{ k_contract, .{ .name = "core", .module = kmake(b, b.path("src/core/ids.zig"), &.{}) } }) };
    const objs = b.allocator.alloc(*Compile, models.len) catch @panic("OOM");
    for (models, gen, dev_mods, kernel_models, objs) |m, src, *dm, *kone, *obj| {
        const line = b.fmt("pub const {s} = @import(\"{s}\");\n", .{ m.name, m.name });
        agg.appendSlice(b.allocator, line) catch @panic("OOM");
        dm.* = c.make(src, &.{contract});
        // The device kernels compile at .fast, where VerA's Debug-only Model
        // field (`su_ok`) does not exist; `gpu_kernels` makes the host's
        // device object drop it too, so a Model row has one size on both sides.
        // Each wrapper needs its own cache entry. A shared WriteFiles step
        // changes every wrapper's path when just one model/option changes.
        // Outside Debug the contract checks are already off, so CPU and GPU
        // builds can use the exact same host object and wrapper.
        // ltra also gets models/ltra_ac.zig, its exact AC term (eval.zig AcTerms).
        const ltra = std.mem.eql(u8, m.name, "ltra");
        const one_src = b.addWriteFiles().add(b.fmt("{s}/models.zig", .{m.name}), b.fmt("{s}{s}{s}", .{
            line,
            if (c.gpu_kernels or c.optimize != .debug) "pub const gpu_kernels = true;\n" else "",
            if (ltra) "pub const ltra_ac = @import(\"ltra_ac\");\n" else "",
        }));
        const one = c.make(one_src, &.{.{ .name = m.name, .module = dm.* }});
        kone.* = kmake(b, one_src, &.{.{ .name = m.name, .module = kmake(b, src, &.{k_contract}) }});
        if (ltra) {
            one.addImport("ltra_ac", c.make(b.path("models/ltra_ac.zig"), &.{}));
            kone.*.addImport("ltra_ac", kmake(b, b.path("models/ltra_ac.zig"), &.{}));
        }
        const host = c.make(b.path("src/device/eval.zig"), &.{ contract, .{ .name = "models", .module = one }, .{ .name = "device_abi", .module = abi_dev }, object_gomp });
        host.link_libc = libc;
        // The callconv(.auto) vtable gains a hidden *StackTrace when tracing is on.
        host.error_tracing = c.optimize == .debug;
        obj.* = b.addObject(.{ .name = b.fmt("dev_{s}", .{m.name}), .root_module = host, .use_llvm = c.use_llvm });
    }
    const models_mod = c.make(b.addWriteFiles().add("models.zig", agg.items), &.{});
    for (models, dev_mods) |m, dm| models_mod.addImport(m.name, dm);

    // gompute: `kernels/lane_step.zig`'s exp and log, the same on the host and in the kernels.
    const solver = c.make(b.path("src/solver/root.zig"), &.{ core, build_options, gomp });
    // `.meas` evaluation: output prints it, a transient watches its cards resolve.
    const measure: Import = .{ .name = "measure", .module = c.make(b.path("src/output/measure/root.zig"), &.{core}) };
    const netlist: Import = .{ .name = "netlist", .module = c.make(b.path("src/frontend/Netlist.zig"), &.{core}) };
    // The S- and W-element fits: numerics over a data file, no card grammar.
    const wfit: Import = .{ .name = "wfit", .module = c.make(b.path("src/frontend/fit/wfit.zig"), &.{ core, netlist }) };
    const output = c.make(b.path("src/output/root.zig"), &.{ core, measure });
    var uppers: [2]Upper = undefined;
    for (&uppers, [_]*Module{ hdl_paths.ship, hdl_paths.tests }) |*upper, paths| {
        const device: Import = .{ .name = "device", .module = c.make(b.path("src/device/root.zig"), &.{
            .{ .name = "models", .module = models_mod },
            abi,
            core,
            .{ .name = "fastvaf", .module = vera.module("vera") },
            .{ .name = "zigbuild", .module = vera.module("zigbuild") },
            .{ .name = "vera_sim", .module = vera.module("sim") },
            .{ .name = "vera_digital", .module = vera.module("digital") },
            .{ .name = "build_options", .module = paths },
        }) };
        device.module.link_libc = libc;
        const analysis = c.make(b.path("src/analysis/root.zig"), &.{ .{ .name = "solver", .module = solver }, core, device, gomp, build_options, measure });
        analysis.link_libc = libc;
        const builder: Import = .{ .name = "builder", .module = c.make(b.path("src/frontend/Circuit.zig"), &.{ core, device, netlist, wfit }) };
        const frontend = c.make(b.path("src/frontend/Jobs.zig"), &.{ core, device, netlist, builder });
        upper.* = .{
            .device = device.module,
            .analysis = analysis,
            .builder = builder.module,
            .frontend = frontend,
            .espice = c.make(b.path("src/espice.zig"), &.{
                core,
                .{ .name = "analysis", .module = analysis },
                .{ .name = "frontend", .module = frontend },
                .{ .name = "output", .module = output },
            }),
        };
    }
    return .{
        .core = core.module,
        .abi = abi.module,
        .eval = eval,
        .models = models_mod,
        .kernel_models = kernel_models,
        .kernel_contract = k_contract,
        .kernel_abi = k_abi,
        .objs = objs,
        .solver = solver,
        .netlist = netlist.module,
        .wfit = wfit.module,
        .output = output,
        .measure = measure.module,
        .ship = uppers[0],
        .tests = uppers[1],
    };
}

fn corpus(b: *Build, runner: *Compile, exe: *Compile, vpi: ?*Compile, args: []const []const u8) *Build.Step.Run {
    const r = b.addRunArtifact(runner);
    r.setCwd(b.path("."));
    r.addArtifactArg2(exe, .{});
    if (vpi) |v| {
        r.addArg("--vpi-fixture");
        r.addArtifactArg(v);
    } else r.stdio = .inherit;
    // Debug runs the slowest decks (stress/scaling_inverter_chain_4k,
    // tran/ltra_tran_long_run_past_8192) in ~620 s under load, past the
    // runner's 300 s default. A later passthrough --timeout still wins.
    if (exe.root_module.optimize == .debug) r.addArgs(&.{ "--timeout", "1200" });
    r.addArgs(args);
    r.addPassthruArgs();
    return r;
}

/// What the espice, C API, exe-root and corpus-harness tests read at run
/// time: decks with their includes and models, the docs' examples, and
/// opvars' model.
const test_data_dirs = [_][]const u8{ "tests/conformance/tests/netlist", "docs/examples", "src/tests/opvars.assets", "src/tests/periodic_digital.assets", "src/tests/stepmachine.assets" };

/// What `nix develop` sets anew on every call (its temporary directory),
/// and OLDPWD and ZIG_PROGRESS, which also vary per call; no test reads one.
const per_call_env = [_][]const u8{ "NIX_BUILD_TOP", "TMPDIR", "TMP", "TEMP", "TEMPDIR", "OLDPWD", "ZIG_PROGRESS" };

/// Sets `key` to `value` for `run`'s child, a test binary, whose runner
/// rejects any argument it does not know (lib/compiler/test_runner.zig:62).
/// One variable clones this build's whole environment into the step, and
/// the Maker hashes all of it into the run's key (Maker Run.zig:60-67), so
/// this then drops what differs per call (`per_call_env`) or per checkout
/// (a value holding the build root: PWD, out, NIX_LDFLAGS), and a rerun
/// with nothing changed is a hit. PATH stays; the child, with no TMPDIR,
/// uses /tmp.
fn setTestEnv(b: *Build, run: *Build.Step.Run, key: []const u8, value: []const u8) void {
    run.setEnvironmentVariable(key, value);
    const env = run.getEnvMap();
    // Absolute unless --build-file names a relative directory (Maker.zig:1155).
    const root = pathFromRoot(b, b, "");
    var i = env.count();
    while (i > 0) {
        i -= 1;
        const name = env.keys()[i];
        if (std.mem.eql(u8, name, key) or std.mem.eql(u8, name, "PATH")) continue;
        const per_call = for (per_call_env) |p| {
            if (std.mem.eql(u8, name, p)) break true;
        } else false;
        const per_checkout = std.fs.path.isAbsolute(root) and std.mem.find(u8, env.values()[i], root) != null;
        if (per_call or per_checkout) _ = env.orderedRemove(name);
    }
    std.debug.assert(std.mem.eql(u8, env.get(key).?, value));
    for (per_call_env) |p| std.debug.assert(!env.contains(p));
}

/// Every file under each of `dirs` (build-root relative), sorted, so a run
/// that reads them declares them (`addFileInput`) and reruns when one
/// changes: a Run step takes no directory input, as a directory argument
/// hashes its path alone (Maker Run.zig:110-120).
fn treeFiles(b: *Build, dirs: []const []const u8) []const Build.LazyPath {
    const io = b.graph.io;
    var paths: std.ArrayList([]const u8) = .empty;
    for (dirs) |sub| {
        // A flake's source has no submodules (tests/conformance), and an
        // install reads none of these: declare nothing. A test run still
        // fails without them; the corpus runner refuses an empty catalog.
        var dir = b.root.openDir(io, sub, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => std.debug.panic("{s}: {t}", .{ sub, err }),
        };
        b.dependOnDirectoryContents(b.path(sub));
        defer dir.close(io);
        var walker = dir.walk(b.allocator) catch @panic("OOM");
        defer walker.deinit();
        while (walker.next(io) catch |err| std.debug.panic("{s}: {t}", .{ sub, err })) |e| {
            const path = b.fmt("{s}/{s}", .{ sub, e.path });
            switch (e.kind) {
                .file => paths.append(b.allocator, path) catch @panic("OOM"),
                .directory => b.dependOnDirectoryContents(b.path(path)),
                else => {},
            }
        }
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    const out = b.allocator.alloc(Build.LazyPath, paths.items.len) catch @panic("OOM");
    for (out, paths.items) |*lazy, path| lazy.* = b.path(path);
    return out;
}

/// "A module importing `name` must be rooted under one of `allowed`", checked on shipped graphs.
const restricted_imports = [_]struct { name: []const u8, allowed: []const []const u8 }{
    .{ .name = "solver", .allowed = &.{"src/analysis/"} },
    .{ .name = "analysis", .allowed = &.{"src/espice.zig"} },
    .{ .name = "frontend", .allowed = &.{"src/espice.zig"} },
    .{ .name = "output", .allowed = &.{"src/espice.zig"} },
    .{ .name = "netlist", .allowed = &.{"src/frontend/"} },
    .{ .name = "builder", .allowed = &.{"src/frontend/"} },
    .{ .name = "wfit", .allowed = &.{"src/frontend/"} },
    .{ .name = "espice", .allowed = &.{ "src/main.zig", "src/c_api.zig" } },
};

fn checkModuleGraph(b: *Build, root: *Module) void {
    for (root.getGraph().modules) |m| {
        const src = m.root_source_file orelse continue;
        if (src != .src_path or src.src_path.owner != b) continue;
        const from = src.src_path.sub_path;
        for (m.import_table.keys()) |name| for (restricted_imports) |rule| {
            if (!std.mem.eql(u8, rule.name, name)) continue;
            for (rule.allowed) |prefix| {
                if (std.mem.startsWith(u8, from, prefix)) break;
            } else std.debug.panic("module graph: {s} imports {s}, which restricted_imports forbids", .{ from, name });
        };
    }
}

/// The parts of the `test` step that `-Dtest-roots` selects: every part when
/// the option is absent. One part is one test binary, the corpus run, the
/// metamorphic corpus run, the codegen probes or the C example.
const Parts = struct {
    only: ?[]const u8,

    const list = "espice, c_api, exe, netlist, wfit, lang, esp, elab, frontend, builder, analysis, core, solver, output, measure, device, abi, eval, math_agree, errors, catalog, select_agree, ltra_ac, tools, bench, corpus, metamorphic, probes, c_example";

    /// Makes `test` depend on `part` when `name` is selected.
    fn add(self: Parts, step: *Build.Step, name: []const u8, part: *Build.Step) void {
        std.debug.assert(known(name));
        if (self.has(name)) step.dependOn(part);
    }

    fn has(self: Parts, name: []const u8) bool {
        var it = std.mem.tokenizeAny(u8, self.only orelse return true, ", ");
        while (it.next()) |x| if (std.mem.eql(u8, x, name)) return true;
        return false;
    }

    /// A name outside `list`, or none at all, stops the build: a typo must
    /// not pass by running nothing.
    fn validate(self: Parts) void {
        var it = std.mem.tokenizeAny(u8, self.only orelse return, ", ");
        var n: usize = 0;
        while (it.next()) |x| : (n += 1) if (!known(x)) std.debug.panic("-Dtest-roots: no part named '{s}'; the parts are: {s}", .{ x, list });
        if (n == 0) std.debug.panic("-Dtest-roots names no part; the parts are: {s}", .{list});
    }

    fn known(name: []const u8) bool {
        var it = std.mem.tokenizeAny(u8, list, ", ");
        while (it.next()) |x| if (std.mem.eql(u8, x, name)) return true;
        return false;
    }
};

/// One test binary from a fresh copy of `m`: `addObject` mutates its module.
const HostTest = struct {
    b: *Build,
    exe: *Compile,
    objs: []const *Compile,
    /// `check`: the union of every root's `check-<root>`.
    check: *Build.Step,
    filters: []const []const u8,

    /// Also adds the root's type-check (no binary) to `check` and as its own
    /// `check-<root>` step (`checkName`), the target of one edit loop's watch.
    fn run(self: HostTest, m: *Module, extra: []const Import, devices: bool) *Build.Step.Run {
        const b = self.b;
        const check = b.addTest(.{ .name = "check", .root_module = self.copy(m, extra), .use_llvm = false });
        self.check.dependOn(&check.step);
        const root = m.root_source_file.?.src_path.sub_path;
        b.step(b.fmt("check-{s}", .{checkName(b, root)}), b.fmt("Type-check {s} alone (the edit loop)", .{root})).dependOn(&check.step);
        const mod = self.copy(m, extra);
        mod.link_objects.appendSlice(self.b.allocator, m.link_objects.items) catch @panic("OOM");
        mod.include_dirs.appendSlice(self.b.allocator, m.include_dirs.items) catch @panic("OOM");
        if (devices) for (self.objs) |o| mod.addObject(o);
        const run_tests = b.addRunArtifact(b.addTest(.{ .root_module = mod, .filters = self.filters, .use_llvm = self.exe.use_llvm, .use_lld = self.exe.use_lld }));
        b.step(b.fmt("test-{s}", .{checkName(b, root)}), b.fmt("Run {s}'s unit tests alone", .{root})).dependOn(&run_tests.step);
        return run_tests;
    }

    fn copy(self: HostTest, m: *Module, extra: []const Import) *Module {
        const mod = self.b.createModule(.{
            .root_source_file = m.root_source_file,
            .target = m.resolved_target,
            .optimize = m.optimize,
            .strip = m.strip,
            .single_threaded = m.single_threaded,
            .link_libc = true,
        });
        var it = m.import_table.iterator();
        while (it.next()) |e| mod.addImport(e.key_ptr.*, e.value_ptr.*);
        for (extra) |e| mod.addImport(e.name, e.module); // replaces a same-named import
        return mod;
    }
};

/// `check-<name>`'s name for the test root at `sub_path`: under src/, with
/// no `.zig` or final `/root`, `/` as `-` (src/core/root.zig is core,
/// src/device/tests/eval.zig is device-tests-eval).
fn checkName(b: *Build, sub_path: []const u8) []const u8 {
    var name = std.mem.cutPrefix(u8, sub_path, "src/") orelse sub_path;
    name = std.mem.cutSuffix(u8, name, ".zig") orelse name;
    name = std.mem.cutSuffix(u8, name, "/root") orelse name;
    const out = b.allocator.dupe(u8, name) catch @panic("OOM");
    std.mem.replaceScalar(u8, out, '/', '-');
    return out;
}

const Model = struct {
    name: []const u8,
    file: []const u8,
    src: Build.LazyPath,
    module: []const u8,
    std: ?[]const u8 = null,
    inc_dirs: []const Build.LazyPath = &.{},
    hdl: Hdl,
    heavy: bool,
    include: ?[]const u8 = null,
};

const Hdl = enum { verilog_a, digital };

const hdl_by_ext = std.StaticStringMap(Hdl).initComptime(.{
    .{ ".va", .verilog_a },
    .{ ".v", .digital },
    .{ ".sv", .digital },
    .{ ".vhd", .digital },
    .{ ".vhdl", .digital },
});

/// Variants of one models/ body, compiled as `defines` then `include "base"`.
/// A module's ports and output branch are fixed, so each port count or output
/// kind stays its own device; only the source is shared.
const model_variants = [_]struct { name: []const u8, base: []const u8, defines: []const u8 }{
    .{ .name = "bsource_i", .base = "bsource.va", .defines = "`define BSRC_CURRENT\n" },
    .{ .name = "bsource_d", .base = "bsource.va", .defines = "`define BSRC_DDT\n" },
    .{ .name = "bsource_di", .base = "bsource.va", .defines = "`define BSRC_CURRENT\n`define BSRC_DDT\n" },
    .{ .name = "vccs_laplace", .base = "vcvs_laplace.va", .defines = "`define LAPLACE_CURRENT\n" },
    .{ .name = "vcvs_pole", .base = "vcvs_laplace.va", .defines = "`define LAPLACE_ZP\n" },
    .{ .name = "vccs_pole", .base = "vcvs_laplace.va", .defines = "`define LAPLACE_ZP\n`define LAPLACE_CURRENT\n" },
    .{ .name = "sparam_2", .base = "sparam_1.va", .defines = "`define SP_N 2\n`define SP_2\n" },
    .{ .name = "sparam_3", .base = "sparam_1.va", .defines = "`define SP_N 3\n`define SP_3\n" },
    .{ .name = "sparam_4", .base = "sparam_1.va", .defines = "`define SP_N 4\n`define SP_4\n" },
    .{ .name = "wline_2", .base = "wline_1.va", .defines = "`define W_N 2\n`define W_2\n" },
    .{ .name = "wline_3", .base = "wline_1.va", .defines = "`define W_N 3\n`define W_3\n" },
    .{ .name = "wline_4", .base = "wline_1.va", .defines = "`define W_N 4\n`define W_4\n" },
    .{ .name = "coupled_ltra3", .base = "coupled_ltra.va", .defines = "`define CPL_N 3\n`define CPL_MODULE coupled_ltra3\n" },
    .{ .name = "coupled_ltra4", .base = "coupled_ltra.va", .defines = "`define CPL_N 4\n`define CPL_MODULE coupled_ltra4\n" },
    // The self-heated diode (diode.va's header); net_devices.zig builds it.
    .{ .name = "diode_t", .base = "diode.va", .defines = "`define SELFHEATING\n" },
};

/// Third-party model releases, vendored in models/ as one file each (the
/// release's include files inlined; licence files as `<release>_LICENSE.txt`).
/// Their module names and keyword sets differ from the file stems, so they
/// are listed here and skipped by the directory scan.
const upstream_models = [_]struct {
    name: []const u8,
    file: []const u8,
    module: []const u8,
    std: ?[]const u8 = null,
}{
    .{ .name = "psp103", .file = "psp103.va", .module = "PSP103VA" },
    .{ .name = "psp103_nqs", .file = "psp103_nqs.va", .module = "PSPNQS103VA" },
    .{ .name = "psp103t", .file = "psp103t.va", .module = "PSP103TVA" },
    .{ .name = "juncap200", .file = "juncap200.va", .module = "JUNCAP200" },
    .{ .name = "psp104", .file = "psp104.va", .module = "PSP104VA" },
    .{ .name = "psp104_nqs", .file = "psp104_nqs.va", .module = "PSPNQS104VA" },
    .{ .name = "psp104t", .file = "psp104t.va", .module = "PSP104TVA" },
    .{ .name = "bsimimg", .file = "bsimimg.va", .module = "bsimimg" },
    .{ .name = "bsimcmg", .file = "bsimcmg.va", .module = "bsimcmg_va", .std = "VAMS-2.3" },
    .{ .name = "bsimbulk", .file = "bsimbulk.va", .module = "bsimbulk" },
    .{ .name = "bsimsoi_va", .file = "bsimsoi.va", .module = "bsimsoi" },
    .{ .name = "l_utsoi", .file = "L_UTSOI_102.va", .module = "l_utsoi" },
    .{ .name = "hisimhv_va", .file = "hisimhv.va", .module = "hisimhv_va" },
    .{ .name = "hisimsoi", .file = "hisimsoi.va", .module = "hisimsoi_va", .std = "VAMS-2.3" },
    .{ .name = "hisimsotb", .file = "hisimsotb.va", .module = "hisimsotb_va", .std = "VAMS-2.3" },
    .{ .name = "mosvar", .file = "mosvar.va", .module = "mosvar" },
    .{ .name = "hicumL2_va", .file = "hicumL2_v320.va", .module = "hicumL2va" },
    .{ .name = "hicumL0", .file = "hicumL0_v2p1p0.va", .module = "hicumL0va" },
    .{ .name = "mextram", .file = "bjt505.va", .module = "bjt505_va" },
    .{ .name = "mextram_t", .file = "bjt505t.va", .module = "bjt505t_va" },
    .{ .name = "diode_cmc", .file = "diode_cmc.va", .module = "DIODE_CMC" },
    .{ .name = "r2_cmc", .file = "r2_cmc.va", .module = "r2_cmc" },
    .{ .name = "r3_cmc", .file = "r3_cmc.va", .module = "r3_cmc" },
    .{ .name = "asmhemt", .file = "asmhemt.va", .module = "asmhemt" },
    .{ .name = "mvsg", .file = "mvsg_cmc_5.0.0.va", .module = "mvsg_cmc" },
    .{ .name = "asmesd", .file = "asmesd.va", .module = "asmesd" },
    .{ .name = "asmesd_dio", .file = "asmesd_dio.va", .module = "asmesd_dio" },
};

/// Whether the models/ scan skips `file`: an upstream release, built from
/// `upstream_models` instead.
fn upstreamFile(file: []const u8) bool {
    for (upstream_models) |u| if (std.mem.eql(u8, u.file, file)) return true;
    return false;
}

/// Source size from which a model's GPU compile goes on the serial heavy lanes.
const heavy_model_bytes: u64 = 20 * 1024;

/// GPU kernel stack frames past the 262,136 B limit (CUDA's and amdgcn's).
/// Empty since VerA v0.11.0's sparse layout: the largest is mvsg at 47 KB on
/// sm_89 and asmhemt at 113 KB on gfx1100 (dev/research/gpu-lane-e1.md §5).
const gpu_host_only = std.StaticStringMap(void).initComptime(.{});

/// Upstream sources with a non-LRM string escape (W0149) we cannot edit.
const escape_models = std.StaticStringMap(void).initComptime(.{ .{"hisim2_va"}, .{"hisimsotb"} });

fn discoverModels(b: *Build) []const Model {
    const io = b.graph.io;
    var out: std.ArrayList(Model) = .empty;
    b.dependOnDirectoryContents(b.path("models"));
    var dir = b.root.openDir(io, "models", .{ .iterate = true }) catch @panic("models/ missing");
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch @panic("models/ iterate failed")) |e| {
        if (e.kind != .file) continue;
        const hdl = hdl_by_ext.get(std.fs.path.extension(e.name)) orelse continue;
        if (upstreamFile(e.name)) continue;
        const name = std.fs.path.stem(e.name);
        b.dependOnFileMetadata(b.path(b.fmt("models/{s}", .{e.name})));
        const size = (dir.statFile(io, e.name, .{}) catch @panic("models/ stat failed")).size;
        out.append(b.allocator, .{
            .name = b.dupe(name),
            .file = b.dupe(e.name),
            .src = b.path(b.fmt("models/{s}", .{e.name})),
            .module = b.dupe(name),
            .hdl = hdl,
            .heavy = size >= heavy_model_bytes,
        }) catch @panic("OOM");
    }
    for (model_variants) |v| {
        const size = (dir.statFile(io, v.base, .{}) catch @panic("models/ stat failed")).size;
        out.append(b.allocator, .{
            .name = v.name,
            .file = v.base,
            .src = b.addWriteFiles().add(b.fmt("{s}.va", .{v.name}), b.fmt("{s}`include \"{s}\"\n", .{ v.defines, v.base })),
            .module = v.name,
            .hdl = .verilog_a,
            .heavy = size >= heavy_model_bytes,
            .include = v.base,
        }) catch @panic("OOM");
    }
    for (upstream_models) |u| {
        const inc_dirs = b.allocator.dupe(Build.LazyPath, &.{b.path("models")}) catch @panic("OOM");
        out.append(b.allocator, .{
            .name = u.name,
            .file = u.file,
            .src = b.path(b.fmt("models/{s}", .{u.file})),
            .module = u.module,
            .std = u.std,
            .inc_dirs = inc_dirs,
            .hdl = .verilog_a,
            .heavy = true, // every release is well past heavy_model_bytes
        }) catch @panic("OOM");
    }
    std.mem.sort(Model, out.items, {}, struct {
        fn lt(_: void, a: Model, c: Model) bool {
            return std.mem.lessThan(u8, a.name, c.name);
        }
    }.lt);
    for (out.items[1..], out.items[0 .. out.items.len - 1]) |cur, prev| {
        if (std.mem.eql(u8, cur.name, prev.name))
            std.debug.panic("models/{s} and models/{s} share the stem '{s}'", .{ prev.file, cur.file, cur.name });
    }
    return out.items;
}

/// Every file under VerA's `lib/contract/`, which `lib/contract.zig` imports:
/// a model's regeneration reads them all, so each is an input of its run.
fn contractFiles(b: *Build, vera: *Build) []const Build.LazyPath {
    const io = b.graph.io;
    var out: std.ArrayList(Build.LazyPath) = .empty;
    var dir = vera.root.openDir(io, "lib/contract", .{ .iterate = true }) catch @panic("VerA lib/contract/ missing");
    defer dir.close(io);
    var walker = dir.walk(b.allocator) catch @panic("OOM");
    defer walker.deinit();
    while (walker.next(io) catch @panic("VerA lib/contract/ walk failed")) |e| {
        if (e.kind != .file) continue;
        out.append(b.allocator, vera.path(b.fmt("lib/contract/{s}", .{e.path}))) catch @panic("OOM");
    }
    return out.items;
}

fn gpuArch(arch: []const u8) gompute_build.CudaOptions {
    if (std.mem.eql(u8, arch, "none")) return .{ .enabled = false };
    if (std.mem.eql(u8, arch, "auto")) return .{};
    return .{ .gpu = .{ .name = arch } };
}

fn deviceKernelImports(_: *Build, _: Build.ResolvedTarget, _: std.lang.Optimize, ctx: ?*anyopaque) []const Import {
    const imports: [*]const Import = @ptrCast(@alignCast(ctx.?));
    return imports[0..4];
}

fn laneKernelImports(_: *Build, _: Build.ResolvedTarget, _: std.lang.Optimize, ctx: ?*anyopaque) []const Import {
    const imports: [*]const Import = @ptrCast(@alignCast(ctx.?));
    return imports[0..1];
}

/// The VerA commit `espice --version` names: the one build.zig.zon pins,
/// or for a `--fork=<VerA>` checkout its `git describe` ("-dirty" with
/// uncommitted edits), or the fork's path when it is no git checkout.
fn veraCommit(b: *Build, vera: *Build) []const u8 {
    const root = pathFromRoot(b, vera, "");
    if (std.mem.eql(u8, std.fs.path.basename(root), vera.pkg_hash)) {
        const url = @import("build.zig.zon").dependencies.vera.url;
        return url[std.mem.lastIndexOfScalar(u8, url, '#').? + 1 ..];
    }
    // HEAD and the working tree are configure inputs Zig cannot track.
    b.graph.poisonCache();
    // Not a checkout of its own: git would describe an enclosing repository.
    std.Io.Dir.cwd().access(b.graph.io, pathFromRoot(b, vera, ".git"), .{}) catch return root;
    var code: u8 = undefined;
    const out = b.runAllowFail(&.{ "git", "-C", root, "describe", "--always", "--dirty", "--abbrev=40", "--exclude=*" }, &code, .ignore) catch return root;
    return std.mem.trimEnd(u8, out, "\n");
}

/// `sub_path` under `owner`'s package root, resolved against `b`'s:
/// absolute, as Maker.zig:1155 hands the configurer an absolute build root
/// unless --build-file names a relative directory.
fn pathFromRoot(b: *Build, owner: *Build, sub_path: []const u8) []u8 {
    const top = b.root.root_dir.path orelse ".";
    const dep = owner.root.root_dir.path orelse ".";
    return b.pathResolve(&.{ top, b.root.sub_path, dep, owner.root.sub_path, sub_path });
}

/// `path` relative to `b`'s build root when it lies under it (a pinned
/// package sits in zig-pkg/), else unchanged (a `--fork` checkout elsewhere).
fn underBuildRoot(b: *Build, path: []const u8) []const u8 {
    const rest = std.mem.cutPrefix(u8, path, pathFromRoot(b, b, "")) orelse return path;
    return std.mem.cutPrefix(u8, rest, std.fs.path.sep_str) orelse path;
}
