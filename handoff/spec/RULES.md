# Rules for every implementer (read fully before the spec)

You implement ONE section from ONE spec file, in ONE worktree. The spec is law.
You do not design. You do not improve. You type what the spec says, run the
commands the spec gives, and stop when something does not match.

## Never

1. Never type `zig` or `nix` yourself, in any form. A full build takes over
   45 minutes and fills the disk. The ONLY way you run Zig is the wrapper
   script, from the top of your own worktree:

       Q=handoff/bin/q
       $Q test core [filter]            unit tests of src/core            (2 s)
       $Q test measure [filter]         unit tests of src/output/measure  (1 s)
       $Q test output [filter]          unit tests of src/output          (2 s)
       $Q test solver [filter]          unit tests of src/solver          (16 s)
       $Q test file <path.zig> [filter] unit tests of one file that imports only std and core (1 s)
       $Q check <root>                  type-check one root, no binary    (6-20 s); `$Q roots` lists the roots
       $Q bench <path.zig> [args...]    ReleaseFast run of one leaf file with main(): a speed number
       $Q asm <path.zig>                ReleaseFast assembly of one leaf file
       $Q style <file>...               house style check (prints only Q_EXIT=0 when clean)
       $Q fmt <file>...                 formatting check
       $Q fix <file>...                 reformat the files you name

   Its last output line is always `Q_EXIT=<code>`; 0 is success. Run the
   lines your spec gives; if your spec prints a raw `nix develop .#ci -c zig
   test ...` line, run the equivalent `$Q test ...` line instead. `$Q check`
   only proves the code compiles: it runs NO tests. Tests of roots that `$Q
   test` does not list (device, analysis, frontend, the driver) link a
   multi-GB binary: run them ONLY where your spec's step names it, as
   `Q_LANE=1 $Q utest <root>` (2 to 5 minutes; a lock queues you behind
   other runs, up to an hour), ONCE after the step's commit, never to
   explore, never twice for the same commit. Its totals are in the line
   `run test N pass (M total)` or `N passed; K skipped; F failed`; the full
   log path is printed as `Q_UTEST full log: ...`. Where an older spec says
   "send a TEST REQUEST to verify-runner", run that same root yourself this
   way instead. Run it in the FOREGROUND with the Bash tool's timeout at
   600000 ms. If it outlives that and is moved to the background, do NOT
   end your turn and do NOT wait for a notice (it may never come): run
   `$Q wait <root>` in the foreground at once; it blocks up to 9 minutes,
   then prints the run's `Q_UTEST totals:` and `Q_UTEST failed:` lines and
   `Q_EXIT=<code>`, or `Q_WAIT still running`; repeat it until the totals
   print. The same for a type-check: if `$Q check <root>` outlives the
   tool timeout (it can queue behind other agents' checks), run
   `$Q waitcheck <root>` in the foreground until it prints the check's
   output and `Q_EXIT=<code>`. Never end your turn "waiting for the
   monitor". Never edit the script. Never run `$Q setup`.
2. Never `git push`, never `git reset --hard`, never `git clean`, never
   `git stash` (the stash is shared by every worktree and holds the owner's
   own entries), never rebase, never delete a branch, never touch a remote.
   `gh` is forbidden.
3. Never read or write outside your own worktree, except reading the spec
   directory. `.zig-cache`, `zig-pkg` and `tests/conformance` in your
   worktree are set up for you: never delete, move or edit them.
   The directory `../ESPice`
   (no suffix) is the owner's working tree: never touch it.
4. Never create, edit or delete a file that the spec's file list does not name.
   Never edit `build.zig`, `build.zig.zon`, `flake.nix`, CI files.
5. Never change a test from the spec to make it pass. Never delete, skip,
   comment out or loosen a test. Never change a tolerance.
6. Never guess. If the spec is unclear, contradicts the code, gives a
   signature that does not compile, or a test you believe is wrong: STOP,
   send one message to the spec author named in your prompt with the exact
   file, line, command and compiler output, and wait for the answer.
7. Never add anything the spec does not ask for: no helper "for later", no
   extra pub item, no extra file, no extra dependency, no refactor of
   existing code.

## Always

1. First actions, in this order: read this file, read your spec file fully,
   load the skills `zig`, `code-style`, `doc-comments`, `assertions` with the
   Skill tool, then run `git -C <worktree> status --short` and
   `git -C <worktree> rev-parse --abbrev-ref HEAD` and check they match the
   spec (clean tree, the branch the spec names). Mismatch -> stop and report.
2. Work the spec's steps in the given order. For each step:
   a. write the step's test file text exactly as the spec gives it;
   b. run the step's command: it must FAIL for the reason the spec states
      (red). If it passes or fails for another reason -> stop and ask;
   c. write the code, using the spec's type definitions and signatures
      character for character;
   d. run the command again until it prints the spec's green line
      (`All N tests passed.` with the spec's N);
   e. run `$Q fmt <the step's files>`; when it lists a file, run
      `$Q fix <that file>` (only on files this step created or edited) and
      rerun `$Q fmt` until Q_EXIT=0;
   f. `git add` only the files the step names, `git commit` with the exact
      subject line the spec gives. One commit per step.
3. Zig here is 0.18.0-dev.349. Your memory of older Zig std APIs is often
   wrong for this version. When the compiler rejects a std call, read how
   existing code in your worktree calls the same std API (grep `src/`)
   instead of guessing.
4. One `$Q` command at a time, never two in parallel, never in the
   background. If `$Q test` runs longer than 60 seconds, stop and report:
   something pulled in a module it must not.
5. Code rules that the spec assumes: at most 500 code lines per file; every
   `pub` item has a doc comment that states a fact the signature does not;
   two or more assertions per function; a bound on every loop; no recursion
   on input-controlled depth; no pointer stored in a row (u32 ids only); an
   operating error is returned, a bug hits an assertion.

## Final report (to main, at most 15 lines, no code)

- one line per step: commit hash, subject, tests passed (N of N)
- code lines per created file
- every question you asked and the answer you got (one line each)
- anything in the spec you could not do, with the reason
