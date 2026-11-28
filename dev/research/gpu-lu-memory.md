# Device LU memory: what fits on a card, and what crosses the bus

Scope: the device LU of `src/analysis/gpu/lu.zig` (stage 1 of
dev/solvers/gpu-lu.md): the tables `src/solver/kernels/lu_tables.zig` builds,
the kernels of `src/solver/kernels/lu.zig`, and the run form of the
destination map added on branch `wp/gpulutab` (`src/solver/kernels/lu_runs.zig`).
Every number below is either measured by the census test
(`src/solver/lu_tables_tests.zig`, run with
`ezig build test -Doptimize=Debug -Dgpu=false -Dcuda-arch=none -Dhip-arch=none -Dtest-filter=lu-tables: -- --filter op/dev`,
which prints one `lu-tables census` line per matrix and form) or derived with
the arithmetic shown. Nothing here was run on a GPU; no device speed is
claimed. Card capacities are taken as stated by the brief (8, 24, 48, 80,
141, 192 GB, decimal); which cards have them is **unverified** here (no
primary source opened).

## 1. What the device holds per pivot epoch

Allocated once per query in `GpuLu.init` (`src/analysis/gpu/lu.zig:139-153`):
A (`d_a`, 8·nnz(A)), rhs, y, dx (8n each), plus pinned host mirrors.
Allocated per pivot epoch in `GpuLu.uploadWith` (`lu.zig:587-600`):

| Buffer | Bytes | Source |
|---|---|---|
| `d_idx`, every index table | 4·`Tab.n_idx` | `lu.zig:592-594` |
| `d_val`, the factor values | 8·`Tab.n_val`, `n_val = nnz(L) + nnz(U) + n + 1` | `lu.zig:595`, `lu_tables.zig:129-132` |
| `d_sync`, tickets and done stamps | 4·(16 + 3n + 2·panels) | `lu.zig:597`, `lu_tab.zig` `syncLen` |

`d_idx` is the concatenation of `lu_tables.table_names`
(`lu_tables.zig:45-50`). Its size by kind:

- `dmap`, the flop destinations of every stored-order column. Today's forms
  (`Dform.narrow`/`wide`, `kernels/lu.zig:90-104`): one u16 or u32 slot per
  multiply-add, so 2 or 4 bytes per flop.
- gather tables (`lev_ptr`..`g_u`): two u32 per flop of each gathered column.
- refactor structure (`coff`..`wlev`): per column, per U entry (`ui`, `ul0`,
  `ulen`) and per A entry (`amap`).
- solve schedules (`li`..`tu_slot`): about two u32 per L or U entry, more for
  tail entries listed twice.

Only `dmap` and the gather tables grow with the flop count F; everything else
grows with nnz(L+U), n and nnz(A).

## 2. The census

`F` is the multiply-add count of one refactor; nnzLU counts L, U and the n
pivots. "tables" is `d_idx` plus `d_sync`; "device" adds values and the
per-iteration buffers. Bytes.

| Matrix | n | nnz(A) | nnzLU | F | form | dmap | refactor | gather | solve | tables | values | device | tables / flop |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| circuit300 (kernel tests' circuit) | 300 | 1,444 | 1,671 | 1,807 | u16 (today) | 2,320 | 23,632 | 6,888 | 19,852 | 56,356 | 13,376 | 88,484 | 31.2 |
| | | | | | runs16 | 7,088 | 23,632 | 8 | 19,852 | 54,244 | 13,376 | 86,372 | 30.0 |
| | | | | | runs (wide, `dmap16 = false`) | 11,908 | 23,632 | 8 | 19,852 | 59,064 | 13,376 | 91,192 | 32.7 |
| mesh 200x200 + 32 rails | 40,032 | 301,632 | 3,125,706 | 243,074,777 | u16 (today) | 486,136,236 | 21,001,620 | 60,448 | 39,441,136 | 547,120,528 | 25,005,656 | 575,500,008 | 2.251 |
| | | | | | runs16 | 42,834,116 | 21,001,620 | 8 | 39,441,136 | 103,757,968 | 25,005,656 | 132,137,448 | 0.427 |
| dense tail (5,000 chain + 1,500 block) | 6,500 | 2,274,998 | 15,016,498 | 10,137,753,999 | u16 (today) | 20,275,508,000 | 99,368,004 | 8 | 202,698,968 | 20,577,653,684 | 120,131,992 | 20,716,141,660 | 2.030 |
| | | | | | runs16 | 85,550,984 | 99,368,004 | 8 | 202,698,968 | 387,696,668 | 120,131,992 | 526,184,644 | 0.038 |
| | | | | | runs (wide, `dmap16 = false`) | 171,101,936 | 99,368,004 | 8 | 202,698,968 | 473,247,620 | 120,131,992 | 611,735,596 | 0.047 |

The `runs16` rows are the form `GpuLu.upload` takes on these matrices (every
column under 65,535 slots); the wide rows were measured on the previous cycle
with the same layout (two-word records), to show the cost when a column is
too wide for u16.

Stream statistics of the run forms (`RunStats` in the test): mesh, runs16:
1,542,837 U entries, 9,165,692 runs (5.9 per U entry against 158 flops per
U entry); dense tail, runs16: 7,504,999 U entries, 13,882,747 runs (1.85 per
U entry against 1,351 flops); circuit300, runs16: 686 U entries, 1,086 runs.
In the wide form the dense tail stored 6 U entries (14 flops) as slot lists.

Matrix notes. The mesh is a 5-point grid with 32 rails, each tapping every
25th grid node (`mesh` in the test), ordered by `order.order`. The dense tail
couples each of 5,000 chain unknowns to one of 1,500 fully coupled unknowns;
the engine's ordering eliminates the chain first, and its fill joins the
block, so the factor's dense trailing block is wider than 1,500 (nnzLU 15.0M,
about a 3,900-column square). Its u16 `dmap` alone is F/2 = 5.07e9 words,
past u32: **today's device LU cannot take this matrix on any card**
(`lu_tables.zig:169` now returns `OutOfMemory` before reserving, and
`GpuLu.upload` then takes the run form; before this branch `build` reserved
F/2 words, 20 GB of host memory, then hit `dcol[k] = @intCast(nd)` past u32,
a panic in safety-checked builds).

The ratchet the test asserts (L2): on the mesh and the dense tail the run
form's tables are at least 4x smaller and under one byte per flop (5.27x and
0.427 on the mesh; 53.1x and 0.038 on the dense tail). On circuit300 the
automatic rule keeps today's u16 form, so its bytes do not change (the run
form would be 54,244 against 56,356 there, but is not taken where today's
fits).

## 3. Why the run form scales with the factor

A left-looking update of column k by U entry (i, k) subtracts `L[:,i] · u`
into the slots of column k that hold the rows of L[:,i]. Today's tables store
one destination per multiply-add. The run form stores, per U entry, its runs:
maximal stretches of L[:,i] whose destinations are consecutive slots. That is
only short when the slot layout and the L row order agree, so the run form
keeps each column's U and L blocks in ascending row order (`rankBlocks`,
`lu_runs.zig`), the U values reached through a slot carried in the record
(`kernels/lu.zig` `runUpdate`). Wherever structure nests (a dense block, a
supernode, the rails at the end of every column), an update is one run or a
few. With the stored (DFS) order instead, the mesh took 21.4M runs for 1.54M
U entries and the run form was larger than u16 (measured on the first cut of
this branch: 874 MB against 486 MB of `dmap`).

Record sizes (`lu_runs.emitRuns`): `runs16` (every column under 65,535
slots): one word per U entry (U slot << 16 | run count) and one per run
(column-relative start << 16 | length); never larger than a u32 slot list, so
always runs. `runs` (wider columns): two header words, then the smaller of
two words per run and one word per flop. So per U entry the run form costs
`4 + 4·runs` bytes against `2·len` for today's u16, and `dmap` is bounded by
4·(nnz(U) + runs) where today's is 2·F.

The other tables are unchanged and are what is left: 19.5 bytes per nnzLU
on the mesh (61.0 MB / 3.13M) and 20.1 on the dense tail (302 MB / 15.0M). They
include `ul0`/`ulen`/`ui` (12 bytes per U entry), which the run kernel could
derive from `ui` and `coff`; that and per-table u16 widths are the next
cut if the remaining 26-33 bytes per nnzLU matter.

Bottleneck of the inner loop (gpu-kernel-optimization step 1), stated from
the code, not measured. Today's stored-order loop (`kernels/lu.zig`, the
`U = 4` loop in `column`) does per multiply-add: one `dmap` load (2 or 4 B,
streamed), one L value load (8 B, coalesced), one gathered load and one store
of the destination (8 B each, scattered within the column: in shared memory
for columns of up to `col_max` = 256 slots, in global memory past it), one
multiply and one subtract (no FMA, by contract). FP64 work is 2 flops against
18-20 bytes of global traffic for wide columns: intensity about 0.1 flop/B,
far below any card's ridge point, so it is memory- (and, through the done-stamp
waits, latency-) bound. The run form removes the per-flop index load: per
multiply-add it loads L (8 B, coalesced) and reads and writes consecutive
destination slots (coalesced, vectorizable) and loads one run word per run
(4 B / run length). On the mesh that is 0.43 B of table per flop instead of
2.25; on the dense tail 0.047 instead of 2.03. The PTX instruction counts per
multiply-add of both loops are in section 7.

## 4. The largest factor that fits

Device bytes per epoch, from §1 and the census: today's u16 form needs
`2F + 19.5·nnzLU` of tables (mesh rate; 20.1 on the dense tail) plus
`8·nnzLU` of values; the run form needs 33.2 bytes of tables per nnzLU
(mesh; 25.8 on the dense tail) plus the same values. Two u32 limits apply as well: `n_idx` must stay below
2^32 words (`lu_tables.zig:402-406`), so today's tables stop at F/2 + 4.9
words per nnzLU < 4.29e9, and every value slot has a u32 index, so nnzLU <
4.29e9 (34 GB of values, `lu_tables.zig:128`).

To turn this into "largest factor", F must be tied to nnzLU, and that
depends on the matrix. Two classes, each at its measured ratio held fixed
(an assumption: F/nnzLU grows with size for both, so the old-form rows are
optimistic for larger matrices):

- mesh-like (post-layout RC): F/nnzLU = 77.8 (the census mesh);
- dense-tail-like: F/nnzLU = 675 (the census dense tail).

Bytes per nnzLU, values included: mesh-like, today 2·77.8 + 19.5 + 8 =
183.0, run form 33.2 + 8 = 41.2; dense-tail-like, today 2·675.1 + 20.1 + 8 =
1,378.3, run form 25.8 + 8 = 33.8. The u32 offset cap on `n_idx`, in words
per nnzLU: today (2·77.8 + 19.4)/4 = 43.7 (mesh) and (2·675.1 + 20.1)/4 =
342.6 (dense), so nnzLU ≤ 4.295e9 / 43.7 = 98.3M and 12.5M; run form 33.2/4
= 8.3 and 25.8/4 = 6.45 words, so nnzLU ≤ 517M and 666M. Largest nnzLU
(millions) = min(capacity / bytes per nnzLU, the u32 cap):

| Card | mesh, today | mesh, runs | dense tail, today | dense tail, runs |
|---|---|---|---|---|
| 8 GB | 43.7 | 194 | 5.8 | 237 |
| 24 GB | 98.3 (u32 cap; 131 by memory) | 517 (u32 cap; 583 by memory) | 12.5 (u32 cap; 17.4 by memory) | 666 (u32 cap; 710 by memory) |
| 48 GB | 98.3 (cap) | 517 (cap; 1,165 by memory) | 12.5 (cap) | 666 (cap; 1,420 by memory) |
| 80 GB | 98.3 (cap) | 517 (cap; 1,942 by memory) | 12.5 (cap) | 666 (cap; 2,367 by memory) |
| 141 GB | 98.3 (cap) | 517 (cap; 3,422 by memory) | 12.5 (cap) | 666 (cap; 4,172 by memory) |
| 192 GB | 98.3 (cap) | 517 (cap; 4,295 by the u32 value slots) | 12.5 (cap) | 666 (cap; 4,295 by the u32 value slots) |

Read: on an 8 GB card the run form fits 4.4x (mesh) and 41x (dense tail)
more factor. From 24 GB up both forms stop at the u32 offsets, at about 18 GB
of device bytes today and 21-22 GB with runs: the bigger cards need 64-bit
(or per-table) offsets before their memory helps, and past 4.29e9 value slots
(34 GB of values) a wider slot index too (§6).

The per-iteration buffers (8·nnz(A) + 24n, 3.4 MB on the mesh) are under 3%
of the device bytes in every row and are left out.

## 5. What crosses the host-device bus per Newton iteration

From the code on this branch (the line numbers of
dev/research/per-step-speed.md §1.2 predate it; the byte counts there are
confirmed). Pinned rate recorded in the tree: about 11 GB/s
(`src/analysis/gpu/context_cost.zig:197`, RTX 4060 Laptop, PCIe 4.0 x8 per
`context_cost.zig:189-190`).

Device LU, host-formed A (`GpuLu.trySolve`): A up, 8·nnz(A), on a refactor
(`lu.zig:289`); rhs up, 8n (`lu.zig:292`); dx down, 8n, and the fail word,
4 B (`lu.zig:394-395`). The sync header is cleared on the device
(`fillAsync`, `lu.zig:293`), not sent.

Device LU, device-formed A (`GpuLu.solveResident`, G2 of per-step-speed):
the host's diagonal overlay up, 8 bytes per overlay slot (`lu.zig:473`);
rhs up, 8n (`lu.zig:437`); dx and the fail word down as above. The eval
adds x up (8n, `context_eval.zig:224`), the limit pass x and x_old up (16n,
`context_state.zig:218-220`) and its flags down (4 B, `context_state.zig:247`),
and rhs, q and the diagonal g and c down (`context_matrix.zig:127-138`).
Per-step-speed's totals, about 40n up and 40n down per G2 iteration,
stand.

The factor never crosses: `d_val` is written by the refactor kernel and read
by the solve kernels in device memory; it comes down only under
`ESPICE_GPU_LU_CHECK` (`lu.zig:655`). The tables cross once per pivot epoch
(`lu.zig:594`), not per iteration. So the factor's size sets device memory,
not bus traffic: on the mesh the factor is 25 MB of values and the per
iteration traffic about 80n = 3.2 MB.

For nothing to cross per iteration, the Newton loop itself must live on the
device: the update x += dx, the limiting, the convergence and residual gates
and the step control, which the host owns today; the transient lanes already
run them on the device (`src/solver/lane_device.zig`, per-step-speed C13).
Then x, rhs and dx stay in device memory, the eval reads x where the solve
wrote it, and the host reads one converged/failed word per attempt (or
nothing, with the attempt loop on the device). The device LU would need no
change for that: it already takes A, rhs and its sync from device buffers.

## 6. When host streaming or a second card becomes necessary

When values plus tables exceed the card. With the run form that is the
"runs" column of §4: the u32 offsets cap the run form at 517M-666M nnzLU (21-22 GB of device bytes) before
memory does on cards of 24 GB and up; lifting that cap (64-bit offsets, or
one base pointer per table) is a kernel ABI change (`Tab`, `lu_tab.zig`), not
a memory one. Past it, the values themselves hit the u32 slot cap at
nnzLU = 4.29e9 (34 GB of values): a second index width for `coff` and every
slot table.

Streaming the factor from the host instead: a refactor writes every value
once and the left-looking update reads L[:,i] once per U entry that uses it,
so its traffic is at least 8·nnzLU (write-back) and up to 8·F (every L read
from host memory). At the recorded 11 GB/s, the mesh's 25 MB of values is
2.3 ms per refactor at the floor and 177 ms at 8·F; a 50 GB factor is 4.5 s
at the floor (arithmetic). That is why the run form, which keeps the whole
factor on the card for 4-40x more factor per GB, comes before streaming.

A second card: split the columns, each card refactoring its own and reading
the other's finished L columns over the peer link. Per refactor that moves
the L columns a card reads from the other, between 8·nnz(L) and 8·F bytes
in the worst split. The peer link's bandwidth was not measured here and no
primary source was opened (**unverified**); per-step-speed C13 records the
dependency chain, not bandwidth, as the device LU's limiter, which a split
lengthens.

## 7. Inner-loop instruction counts

Static counts from PTX emitted for sm_80 (`zig build-obj -target
nvptx64-cuda -mcpu=sm_80 -O ReleaseFast` of `src/solver/lu_device.zig` with
the pinned Gompute 1.5.0 `src/device.zig`; it compiles, which also shows the
kernel sources still build for the device). Per multiply-add, in the
four-way unrolled loop body of each `arp_lu_refactor*` entry (instructions in
the block / 4); "scratch" is a column of at most `col_max` slots in shared
memory, "in val" a wider one in global memory:

| Kernel (form) | scratch: instr / flop | global loads | shared ld+st | in val: instr / flop | global loads | global stores |
|---|---|---|---|---|---|---|
| `arp_lu_refactor16` (u16, today) | 14.75 | 2 (dmap, L) | 1 + 1 | 12.75 | 3 (dmap, L, dest) | 1 |
| `arp_lu_refactor` (u32, today) | 12.25 | 2 | 1 + 1 | 10.25 | 3 | 1 |
| `arp_lu_refactor_runs16` | 6.75 | 1 (L) | 1 + 1 | 7.25 | 2 (L, dest) | 1 |
| `arp_lu_refactor_runs` | 7.25 | 1 | 1 + 1 | 6.75 | 2 | 1 |

Plus, per run, one 4-byte record load and the loop setup; per U entry one
header load. The gather-form blocks are the same instruction count in all
four entries. Static counts only: not a speed claim, and not checked
against a baseline build of the pre-branch kernels (that comparison was not
run).
