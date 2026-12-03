# The GPU path on a host device; a resident single-circuit Newton loop; one LU over two devices

Branch `wp/gpuhost`. This container has no GPU. Everything below was run on
the **host device** (`-Dgpu-host=true`, section 1): the device code path,
compiled for the CPU. It proves results and counts bytes, launches and
waits. It measures no speed on a card, and nothing here claims any.

## 1. What runs on the host device

`-Dgpu-host=true` changes the build, not the analysis code:

- Every device object (`dev_<model>`) gets a kernel twin (`devk_<model>`):
  `src/device/eval.zig` compiled again for the host, with
  `src/analysis/gpu/host_kernel_gompute.zig` as its `gompute`. That shim is
  the device root's surface: `is_device = true`, `GlobalPtr(T) = [*]T`, and
  `globalIdX` reads a threadlocal the launch sets. Its `exportRaw` exports
  each kernel as a C function `gpuhost__<name>` returning a descriptor
  (`host_abi.Desc`: argument count, packed size, `pack`, `run`). The lane
  root (`src/solver/lane_device.zig`) gets the same twin (`devk_lane`).
- The device LU root (`src/solver/lu_device.zig`) cannot compile for the
  host (block barriers, `addrspace(.shared)` tiles). Its six LU and three
  resident-matrix entry points are restated in `host_lu.zig`, each one call
  into the shared body (`solver.lu_kernels`) with one lane per block, as
  `lu_host.runHost` runs it.
- The analysis module imports `host_gompute.zig` as `gompute`: Gompute
  itself, except that `RawByName`/`rawKernelByName` return the host
  device (`host_device.zig`, `host_stream.zig`). `devices.backend` reads
  `.cuda`, so `--backend cuda` takes the CUDA path; no analysis file
  changed for this.
- The host device: a buffer is host memory charged to its device's
  capacity (8 GiB, `ESPICE_GPU_HOST_MEM_MIB`); past it `alloc` fails with
  `error.AllocFailed`, which `GpuLu.load` already treats as "decline". A
  copy outside its buffer is `error.InvalidArgument`, where a card would
  corrupt memory. A launch copies its arguments (as the driver does) and
  runs the body over its grid on `ESPICE_GPU_HOST_THREADS` threads
  (contiguous id ranges; the LU's ticket kernels on every thread). A
  stream runs work when queued; under capture it records it, and a graph
  replays it, reading pinned memory at replay. A wait under capture fails,
  as it invalidates a capture on a card.
- Kernels are found by name with `dlsym` (the exe is `rdynamic` already;
  the test binaries are under this option).

What does not run here: GPU timings (the cost model's prices are a card's,
so `--backend auto` is meaningless), runtime `.hdl` PTX (`hdl_gpu`), and
the AC/frequency engines (`freq.zig`, `periodic.zig` key on
`gompute_kernels.has_cuda`, which is false in this build).

The census (`host_device.Census`) counts, per process and per query
(`context_stats.hostQuery`, booked at `GpuContext.deinit`): bytes up and
down (every upload and download, queued or blocking, graph replays
included), device-to-device bytes, kernel launches (each node of a
replayed graph), graph replays, host waits (`synchronize` on a stream, an
event or the device) and blocking copies.

## 2. Stage 1 results

Flags on every run: `-Doptimize=Debug -Dgpu=false -Dcuda-arch=none
-Dhip-arch=none -Dgpu-host=true -Dtest-filter=gpu-host:`, environment
`ESPICE_LANES=0` (with lanes on, an explicit GPU backend runs operating
points on the CPU workers, `Executor.prepareGpu`).

| Corpus filter | Command tail | Result |
|---|---|---|
| `op/dev` | `-Dtest-roots=corpus -- --backend cuda --jobs 1 --filter op/dev` | 14 passed, 0 failed, 2 xfail (b3soipd, b4soi: their known gaps) |
| `dc/dev` | `-Dtest-roots=corpus -- ... --filter dc/dev` | 58 passed, 0 failed, 3 xfail (b3soipd_output, b4soi_output, hisimhv) |
| `tran/rc` | `-Dtest-roots=gpu_host,gpu_host_unit,corpus -- ... --filter tran/rc` | 12 passed, 0 failed |

The same `espice` binary on three decks with `ESPICE_GPU_STATS=1` prints
`gpu-stats: resident batches=3 (host-stepped 0) host batches=0`: the corpus
ran on the device path, not a fallback.

The deck differential (`gpu-host: the device path on the host equals the
host path`), the 1-against-4-thread test and the capacity test ran in an
earlier build whose differential compared empty result arrays (a test bug,
fixed since: results are now read per query with `Problem.result`); the
fixed run was stopped unfinished at the session's end. **S2 and S3 are not
verified.** That earlier run did show every one of the 14 decks taking the
device path (one or two device queries, 22 to 102,786 launches each).


## 3. The bus census

Measured with the `espice` binary of the run above (`ESPICE_LANES=0
ESPICE_GPU_STATS=1 espice --backend cuda <deck>`, the `gpu-host:` lines,
`run` = from the end of `GpuContext.init` to its `deinit`), transient
query only:

| Deck | Newton evals | charge evals | steps | up / Newton eval | down / Newton eval | launches / Newton eval | waits / Newton eval | up / step | down / step | waits / step |
|---|---|---|---|---|---|---|---|---|---|---|
| tran/device_mos1_large_signal | 1699 | 1662 | 832 | 261.3 B | 379.5 B | 13.90 | 2.50 | 533.7 B | 774.9 B | 5.10 |
| tran/bench_medium_rc_ladder_50 | 735 | 367 | 368 | 756.0 B | 3018.0 B | 8.50 | 1.50 | 1509.9 B | 6027.8 B | 3.01 |
| tran/bench_mosfet_nmos_cs (unit-test run) | 541 | 536 | 270 | 262.9 B | 346.0 B | 13.01 | 2.59 | 526.8 B | 693.2 B | 5.18 |

Per-eval figures divide all run traffic (charge evals included) by Newton
evals. Setup (models, instances, tapes, tables) is 15.8-51.5 KB per query
and not included. No graph launch and no blocking copy occurred.

Checks against `dev/research/per-step-speed.md` §1.2:

- **Down bytes: verified.** The host device's count equals the context's
  own (`Prof.down`) byte for byte on every query. On the RC ladder
  (n = 62, so 8(n+1) = 504) the down bytes per Newton eval are 3018 =
  16(n+1) + 16 + 8·249: §1.2's G1 row (rhs and q, the ground-pin `kv`, A).
- **Up bytes: verified, with one attribution fix.** On the RC ladder (no
  limiting device) a Newton eval uploads exactly x, 8(n+1) = 504 B, and
  each charge eval x again (735·504 + 367·504 = 555,660 B, the measured
  total). The context's `Prof.up` is higher than the device's run count
  by exactly `uploadBase`'s bytes (16 to 2,896 B per query), which
  `Prof.up` books though they move during `init`.
- **Waits: verified.** 2.50 per Newton eval with limiting devices (one
  eval wait or the limit pass's fused wait, plus a charge wait per
  accepted attempt: 1662 charge waits for 832 steps), 1.50 without; §1.2
  says "about 2 per iteration plus 1 per converged attempt".
- **G2 not measured.** `ESPICE_GPU_LU=1` changed nothing on these decks:
  their factors replay a refactor tape (`lu.tv`, 2048 flops or fewer),
  which `GpuLu.trySolve` declines before forcing applies. A G2 census
  needs a deck with a factor above the tape (no such deck was run).


## 4. Stage 2: a resident single-circuit Newton loop

Stage 2 stopped at R4: residency needs seams in files this work may not
edit. Nothing of Stage 2 is in the tree. This is the design and the exact
changes, measured against the Stage 1 census.

**Why it cannot be done inside the owned files.** One Newton iteration
today is `converger.newton` (`src/solver/converger.zig`) calling, in
order, `hook.assemble` (the device eval, planes down), the factor and
`sys.deviceSolve` (the LU, host or device, dx down), the update
`x += dx` with `updateAndNorm`, the limit pass and the gates, all on host
arrays. The census shows the consequence: on the decks above every
iteration moves the planes down (G0: no deck under 10,000 unknowns takes
the device LU, `Executor.prepareGpuLu`, and the small factors replay a
refactor tape, so `GpuLu.trySolve` declines them even with
`ESPICE_GPU_LU=1`). Keeping x, dx and the gate on the device means the
converger must not touch them per iteration, so the loop itself has to
move. The seam changes, in order:

1. `src/solver/converger.zig`, `newton`, right after `certifyReserve`:
   ```zig
   if (@hasDecl(@TypeOf(sys.*), "residentNewton")) if (try sys.residentNewton(ws, x, t, opts)) |r| return r;
   ```
   (duck-typed like `deviceSolve`; null means "not resident, run the host
   loop"). The residual gate, the plausibility bound and INITFIX handling
   are `opts` fields, so they travel as scalars.
2. `src/analysis/Circuit.zig`: `residentNewton` forwarding to
   `GpuContext.residentNewton` when `gpu` and `lu` are attached, no host
   batch is left (`cpu_batches.len == 0`), no load check, no JFNK pin and
   no `-Dcertify`; else null. Every one of those is a fallback that must
   keep today's path (R3).
3. `src/analysis/gpu/lu.zig`: a `solveDevice(slv, r: Resident, d_rhs,
   d_dx)` that takes rhs from a device buffer and leaves dx there. Today
   `trySolveResident` uploads rhs from `pin_rhs` and downloads dx into
   `pin_dx` (`lu.zig` `enqueueCall`); the pivot-failure word must still
   come down (4 B) so the host can re-pivot (`slv.factored = false`, the
   peel), which is the LU fallback of R3.
4. The device LU must admit every resident query, small ones included:
   `admits` and the tape decline (`lu.tv.items.len != 0`) send small
   factors to the host, and a host LU needs A and rhs down and dx up,
   which is O(n) per iteration by definition. So residency is a policy
   choice per query, not a free win: under it a 30-unknown circuit runs
   its LU on the device.

**The kernels.** The lane kernels do not fit a single circuit as they
are: `arp_lane_update` and `arp_lane_gates` (`lane_device.zig:381-406`)
run one thread per *lane* and loop over all n unknowns inside it
(`B.updateNorm`, `B.residual`), so one circuit would be one thread. A
resident single circuit needs the per-unknown forms, in a new kernel root
under `src/analysis/gpu/` (no edit to `lane_device.zig`):

- `arp_res_update`: thread i does `x[i] += dx[i]` and writes its scaled
  delta `|dx_i| / (reltol·max(|x_i|,|x_old_i|) + tol_i)` into a row
  array; a second launch reduces it with max. Max is exact and
  order-free (NaN aside, which the gate rejects first), so the result is
  bitwise the host's `updateAndNorm` whatever the reduction tree.
- `arp_res_gate`: thread i evaluates the residual gate on row i
  (`converger.residualGate`) and ORs a not-converged bit into one flag
  word; the limit pass already ORs its limited bit there
  (`context_state.zig`, `d_flags`).
- The eval's x is `d_x[cur]` (already resident); the limit kernels read
  it on the device already.

**What would cross per iteration afterwards.** Up: nothing but launch
arguments (alpha, t, iteration: scalars). Down: the flag word (8 B: limited,
not converged, rejected), the device LU's fail word (4 B) and the max
delta (8 B) for the converger's divergence bound: about 20 B, O(1) in n,
against the 600-3,800 B per Newton eval measured in section 3 (and 40n
by §1.2 under G2). Per accepted step: x down once (8n) for step control,
recording and the host LTE, plus the charge tapes the LTE reads (8·n_qt),
as today.

**R3 fallbacks that must stay tested:** a host-only batch (stays on the
host loop), a batch whose limiting is host-only (`stepped`), the device
LU's pivot failure (the host re-pivots, then the device takes the new
epoch), a resident query the audit demotes, and a driver fault mid-loop
(poisoned: the host loop resumes from the last x brought down).

**R2 expectation.** The host's update loop is serial per unknown and the
device's is per thread with a max; the sums inside the eval reduce in tape
order already (`context_scatter.zig`). So the only reordered operation is
the max, which is exact: the result should be bitwise the existing device
path. That is what a host-device test would check first.


## 5. Stage 3: one sparse LU over two devices

Design only (Stage 2 did not complete). Data from the
`gpu-host: two-device split census` test (`host_tests.zig`), which
factors the matrix with the production sparse LU (AMD order), asks
`subtree.Plan` for two lanes and maps lane l of every phase to device l
and the serial tail to device 0. Counted per refactor: each foreign L
column a step reads (its values and pivot, 8 B each), once per device;
per solve: one partial sum per foreign row an L column updates (forward)
and one solution entry per foreign row a U column reads (back); per
device: its columns' values and row indices (12 B per entry).

| Matrix | n | cut | refactor bytes 1->0 | 0->1 | forward solve | back solve | device 0 bytes | device 1 bytes |
|---|---|---|---|---|---|---|---|---|
| 5-point mesh 48x48 | 2304 | 2176 | 80,416 | 0 | 920 | 920 | 468,084 | 286,188 |
| chain of 4000 + supply | 4001 | — | no independent subtrees below any cut | | | | | |

**Partition rule.** The plan's own: below the cut, the components of the
column dependency DAG go to devices by cost (largest first, least loaded
device); from the cut up (separators, supply columns) everything runs on
device 0. A step's dependencies below the cut are all inside its own
component, so the only cross traffic is the tail reading the L columns
the other device finished, once per refactor, and one partial sum per
boundary row per solve.

**Memory each device needs.** Device 0 holds its components and the
whole tail; on the mesh that is 62% of the factor (468 KB against 286
KB). The tail is the top separators, the densest part of the factor, and
it grows faster than the components as the mesh grows (nested
dissection: the top separator of a k x k mesh is a k-column dense block).
So the device that runs out first is device 0, and two devices relieve
it by much less than half.

**Is it worth building?** No, not for the stated case (a factor that
does not fit one card). On the mesh the split frees 38% of the factor
from device 0 and costs 80 KB per refactor across the link (17% of what
device 0 holds), and the tail stays serial on one device. On the chain,
the shape of the 10k-100k chain decks the device LU actually admits
(`lu.zig` `min_flops`), the subtree finder finds a single component: the
chain eliminates as one path, so there is nothing to give a second device
without a different ordering (a nested-dissection cut of the chain into
halves, which `subtree.zig` notes was tried and filled 116x). The
cheaper answer for a factor that does not fit is the host LU (which has
the memory) or a card with more of it. If a mesh-like post-layout case
appears whose tail fits one card while its components do not, the plan
above is the design, and its oracle is bitwise equality with the host LU
on two host devices (`ESPICE_GPU_HOST_DEVICES=2`).


## 6. Must be run on a real card before merging

The host device proves the device path's arithmetic and counts; a card
adds what it cannot: driver behaviour, real concurrency of blocks, PTX/HIP
codegen and timing. Before this branch merges, on a machine with a card:

```sh
nix develop
zig build test -Doptimize=ReleaseSafe -- --backend cuda --jobs 1
zig build test -Doptimize=ReleaseSafe -- --backend auto --jobs 1
zig build test -Doptimize=ReleaseSafe -Dgpu=true -Dcuda-arch=none -Dhip-arch=gfx1100 -- --backend hip --jobs 1
```

and check that a build **without** `-Dgpu-host` still carries kernel
images (`espice --backend cuda` on any `op/device_*` deck reports
`gpu-stats: resident batches=` under `ESPICE_GPU_STATS=1`).
