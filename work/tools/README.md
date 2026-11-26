# work/tools

Tools for the compiler work. The entries live one level up (`work/*.sh`, and `work/suites/` for the
matrices the standard loop does not run); this tree is what they call, grouped by what the reader
needs to know before running something:

| directory | what it is |
|---|---|
| `gates/` | one file per gate `work/gates.sh` runs, plus the harness that proves each gate's red path |
| `lib/` | shared code, sourced or imported by the other tools (never run directly) |
| `source-ast/` | the Zig source-index bridge: four Zig sources, its client, its fixtures, its runner |
| `instruments/` | read-only instruments: they measure and report, they never judge the tree |
| *(root)* | one file each: the shape suite's driver, and the tools a person runs by hand |

Nothing here is a second way to do something a driver already does: `docs/conventions.md` §2.2
names the one right tool per need. A tool locates the repository through `lib/repo.py` (which walks
up to `.git`) rather than by counting `..` levels, so moving a file does not silently repoint it.

## gates/

`work/gates.sh` runs these (a small pool: a quarter of the cores, 2 to 4, each with output in its own log) and reports
one `pass/red/skip` summary with a per-gate line. `--list` prints the names, `--only name[,name...]`
runs a subset, and `--quick` runs the cheap source-shape profile (`--list --quick` prints its members).
The default stays full: quick is an iteration tool, not a closing verdict. A gate takes a path argument
or none and prints its own verdict, so running one directly is the tightest iteration loop.

| gate | tool | what it catches |
|---|---|---|
| `annot` | `check-reject-annotations.py` | every `// error:` and `// note:` annotation of a `tests-reject/` or `tests-probe/iterator-reject/` case matches a distinct line of its own kind that the case actually gets; a log whose case file is gone (stale transcript) is a failure, not a silent zero-case sweep |
| `dup` | `check-duplicate-diagnostics.sh` | no reject log in either corpus prints the same error line twice (one mistake, one diagnostic) |
| `z-unlowered` | `check-z-unlowered.sh` | the pass never hands an unlowered z instruction to the backend |
| `guard` | `check-guard-coverage.py` | every guard message is pinned by a case, or listed in `guard-coverage-allowlist.txt` with a reason (and a pin this gate re-checks); the inventory covers the AstGen and Sema z gates — including the messages Sema builds through `errMsg` before failing with them — plus the lowering pass's own user-facing messages, while its `internal` notes stay out because they name a check rather than a construct. The messages come from the AST bridge's call facts, so a helper spanning several lines is read whole and a `++`-joined message is compared as the text the compiler renders; an allowlist entry no guard produces is itself a failure, and the message-forwarding wrappers are derived from their signature shape rather than listed — transitively, since a wrapper may hand the message to another wrapper — so a new one is reported instead of quietly dropping its guards |
| `zon` | `check-zon-z-keywords.sh` | the ZON reader refuses `zcall`/`zfn` with a message, never a panic (positive control included) |
| `layout` | `check-repo-layout.py` | the root is upstream's tree plus the fork's entries: every `*-upstream` copy equals the baseline byte for byte and mode for mode, no `*-upstream` names anything upstream lacks, `.gitignore` still starts with upstream's lines, and nothing is tracked under the retired `work/zig-src/` |
| `work-tree` | `check-work-tree-hygiene.sh` | the three workspace trees hold only what their contracts allow: `work/log` (run directories within their keep count, allowed shapes, closed sets of suite and gate names, every `run-<suite>` pointer naming a live run of its own suite), `work/tmp` (one directory per run plus `transient/`, `scratch/` and the cache-lock `locks/`, total and hand-run caps), `work/cache` (the budget-table groups, each within its budget, and no script may reach for the hand-run default pair `{local,global}` instead of naming its role), and `work/tools` (source, so the one thing it may not hold is bytecode: a `__pycache__`/`.pyc` means an entry point ran Python without `lib/dir.sh`) |
| `case-batches` | `check-case-batches.py` | the tests batch plan covers every case exactly once, no generated root is tracked, and the classifier still accounts for batch + legacy = total |
| `cache-isolation` | `check-cache-isolation.sh` | a compile never reaches the host cache: the exported global is honoured, a real compile lands in the exported local, and a gate started without cache variables writes nothing into `HOME`/`XDG_CACHE_HOME` |
| `cache-lock` | `check-cache-lock.sh` | the per-group `flock` refuses a second top-level owner by name, releases on exit, and lets a nested owner reuse only its parent's groups |
| `ir-verifier` | `check-ir-verifier.sh` | the LLVM verifier stays in the pipeline: `assertions_on` reads `true`, sits outside every `#if`, and gates both `VerifierPass()` sites |
| `build-config` | `check-build-config.sh` | the build-system stance holds: the mismatched `-Ddev=llvm_only -Denable-llvm=false` pair is rejected by name, `build/stage3.args` pins `llvm_only`, and `CMakeLists.txt` still declares that setting |
| `build-summary` | `check-build-summary-default.sh` | the fork's `zig build` default holds: a successful plain build prints `Build Summary`, `--summary failures`/`none` stay silent, and `--help` no longer calls `failures` the default |
| `unused-decls` | `tidy-zig-layout.py --unused-decls` | a file-scope `const`/`var`/`fn` or import no reachable code references is dead: Zig has no package privacy, so a private declaration is reachable only from its own file and one rule covers a helper, a table, and a namespace import; a declaration named only from another dead declaration is reported too. `extern` is judged like any other name -- it only says the symbol is defined elsewhere and grants no visibility. `export` is exempt for a different reason than visibility: its consumer is the linker, so "no name in this file spells it" is not evidence of being unused. The `pub-visibility` gate asks the other question and does not exempt `export`, so a `pub export fn` nothing elsewhere names is reported there as a surplus `pub`; comments and strings do not count as references |
| `literal-types` | `tidy-zig-layout.py --literal-check` | a declaration whose struct or array literal spells its type twice (`var layout = SlotLayout{};` for a declaration that could write `var layout: SlotLayout = .{};`) is red: the two spellings differ in what a field initializer may read of the destination and in how many stores a packed struct's fields cost, so the anonymous form is a language decision rather than a style preference. The check reports only the rewrites `--literal-types --apply` would perform, never the ones it declines for a stated reason (an inferred array length, a type declared in place, a type that disagrees with the annotation, a comment between the type and the brace) |
| `source-layout` | `tidy-zig-layout.py --check` | the layout normalizer's pending rewrites are a gate, not a dry-run note: `--check` plans the same blank-line, test-order and literal rewrites without writing and exits 1 when any remain, so drift cannot land while nobody remembers to run the tool |
| `test-registration` | `check-test-registration.py` | every internal lowering module is imported by the facade's top-level `test` block: that import is what creates the module's root type and registers its tests, so a new module without a registration line would drop its tests from `test-unit` while every case stays green; the internal file set is derived from the directory and the imports are read from the source index's call facts |
| `test-scope` | `check-test-scopes.py` | every lowering `test` is written at file scope: the source index publishes each test's owner (`null` for file root) and the gate cross-checks that view against the root declaration list, so a test nested in a container cannot silently leave `test-unit` while its module stays imported |
| `source-set-rebase` | `check-source-set-rebase.py` | every span in the merged pass record equals its per-file span plus that file's offset. The merge has to know which fields hold spans, and a key whitelist silently leaves a newer fact file-local -- `first_param_type_span` arrived with schema 10 and 458 functions carried unshifted offsets that readers treated as merged ones. The gate derives the span fields from the bridge's own output, so a fact added later is covered without editing a list |
| `borrows` | `check-borrow-lifetimes.py` | value borrows in `z_lowering.zig` do not outlive their storage (borrowed slices, views, map iterators, and owned slab slices/range inputs read after growth) |
| `view-liveness` | `check-air-view-liveness.py` | no view is read after an append -- the shape that crashed only under `-OReleaseFast`, because a freed buffer still held the right bytes in Debug |
| `zir-lockstep` | `check-zir-data-lockstep.py` | `Zir.Inst.Data` and `Data.FieldEnum` stay in lockstep (the ZIR cache safety tag) |
| `glossary` | `check-glossary-anchors.py` | every code anchor in `docs/glossary.md` still names a symbol that exists |
| `spec-refs` | `check-spec-refs.py` | a test comment states the constraint it relies on instead of a spec section number; the allowlist baseline is empty and only shrinks |
| `source-doc-refs` | `check-source-doc-refs.py` | a compiler comment states the rule instead of naming a file under `docs/`; silent on upstream files that cite upstream's own docs |
| `import-boundaries` | `check-import-boundaries.py` | a fork-owned `foo.zig + foo/` pair keeps its facade boundary: other files under `src/` and `lib/` import only the facade, every internal file is reachable from it, and the rule is derived from the upstream baseline plus the source index's `@import` facts rather than a file-name list |
| `pub-visibility` | `check-pub-visibility.py` | every `pub` in the lowering pass is named by a file other than its own: the verdict reads member and callee names from the source index's expression facts, drops call facts produced by declaration headers, and resolves a member fact's receiver before accepting it as evidence, so a member of another declaration is not evidence for the declaration being audited. Resolution is required at every depth: a static function, a container, and a `const`/`var` member are spelled `Namespace.name` by Zig's grammar, so `instance.staticFn()` and `instance.entries` do not compile and an unresolved receiver of those is missing evidence, not a use; a bare `alloc` elsewhere cannot keep an unrelated `alloc` public. The resolver follows an alias to what it binds, including the namespace a builder's `return struct` introduces, so `pub const Exposed = Builder(void)` makes `Exposed.visit()` a use of that literal's `visit`. Two shapes stay conservative, both because the receiver is a function-local binding the index cannot type: a **method** called through an instance (`writer.appendInst(...)`; `anytype` counts), and a member **read** off a local type alias or `comptime` type parameter (`Alias.entries` -- Zig refuses that spelling on a value, so the receiver is a namespace). A nested `pub` also needs an owner container that a public signature, field, or root alias exposes; a member's own header cannot expose its owner, and a generic function returning a type exposes its body through a public alias. A red row is a real surplus; functions, containers, and root and nested `const`/`var` declarations are read from declaration spans (the index publishes a member's kind and owner), the file-root `pub const Foo = @This();` alias is checked separately, and a container that is also a root `const` produces one row |
| `alloc-storage-reach` | `check-alloc-storage-reach.py` | an `.alloc`'s storage placement is the observable: the derived-address, block-result, drive-argument and ordinary-call pins keep their exact stack/frame counts, and the reason lines separate a crossing the loop carries back around the read from an ordinary one |
| `placement-reach` | `check-placement-reach.py` | every delivery keeps all of its placements reachable (call results, container slots, resume values) |
| `dispatch-shape` | `check-dispatch-shape.py` | a lowered zfn resumes through a switch over dense indexes, not through a computed address |
| `zcall-frame-transfer` | `check-zcall-frame-transfer.py` | a direct zcall calls with the hidden triple: the caller stores the user parameters into the child frame and never loads them back, and the callee reads them from its own frame |
| `zcall-pc-store` | `check-zcall-pc-store.py` | a zcall site records the caller's resume ordinal only in the block its yielded edge targets, not before the yielded/done comparison |
| `zcall-tail-cancel` | `check-zcall-tail-cancel.py` | a pure-return zcall tail (scalar, aggregate `ret_load`, zero-width) omits the `task.canceling` load; effectful, result-reading and defer sites keep it, with the synthesized `{1, 2000}` branch weights |
| `zfn-abi-attrs` | `check-zfn-abi-attrs.py` | a lowered zfn's three hidden parameters state the true alignment and extent of the regions they address (head, frame, result), not the erased `align 1`, and the head's pair is one value across the case |
| `zfn-param-load` | `check-zfn-param-load.py` | a stored user parameter is materialized where its readers run: a reader load, a cleanup entry (one per task, one load per parameter the body reads), a container preheader (entry or continuation root), or the prologue when no single root dominates; never inside a loop and never stored through; every parameter load must also be read, whatever its shape -- a dead one means a placement was overwritten |
| `live-across-suspend-reach` | `check-live-across-suspend-reach.py` | the crossings no emission-order reading can see stay reachable (spill sets, z instruction slots, container slots, allocs) |
| `air-data` | `check-air-data-lockstep.py` | the AIR payload window table stays in lockstep with upstream's own statements about it |
| `walk` | `check-walk-lockstep.py` | the operand walk in `z_lowering.zig` visits what upstream liveness calls visible, and leaves operands unmodeled only for the acknowledged unsupported tags |
| `body-containers` | `check-body-container-lockstep.py` | the body containers the order check walks into are exactly the ones the emitter expands, plus the switch tags both its callers special-case; the two InstLoc locator walks reach the same set minus the try bodies plus the `z_call` cleanup host |
| `suspension-graph-arms` | `check-suspension-graph-arms.py` | every control-flow tag carries an edge arm, derived from upstream rather than listed here: `Air/Liveness.zig`'s `analyzeInst` arms name the containers, branches and terminators, an `analyzeInst*` helper the gate does not know is red, every tag must appear in exactly one arm, the derived container set must equal `TagSets.container`, and the graph's arms must be exactly `(container - lowered try) + branch + terminator + {z_yield, z_call}` |
| `role-coverage` | `check-role-coverage.py` | every tag the operand walk covers is either classified by `useRole`/`Flow.classify` or listed in `role-coverage-allowlist.txt` with a reason from the file's vocabulary, and an allowlisted tag whose gap closed is red -- the gap otherwise falls through to `.escape` and only moves frame bytes, which no case can see; the `null` arm of `useRole` and the arms of `Flow.classify` must also name the same tags in both directions |
| `tag-placement` | `check-tag-placement.py` | every tag the emitter gives an arm to is accounted for: a container, a tag it will not keep in a register, or a per-instruction decision recorded in the check itself; the named debug-arm mirrors in TagSets must still equal the sets their arms classify, so a comptime pin cannot be dropped silently |
| `terminator-arms` | `check-terminator-arms.py` | `genBody`'s no-return arms stay split the way the terminator contract needs: the eleven that consult `zTerminatorFollowedByLabel` are still eleven, and the three that skip it are still the three that say why |
| `failure-origins` | `check-failure-origins.py` | every `failure:` log in `z_lowering.zig` is written by a failure helper that returns a classified `Failure`, the sink's `first` slot has exactly one sticky writer (`FailureSink.refuse`) and one asserting consumer (`absorb`), and the retired `.failure` value returns do not come back |
| `log-schema` | `check-log-schema.py` | every `log.*` line in `z_lowering.zig` starts with a known kebab-case event, every field key is snake_case and declared, failure and self-check records use the same event grammar, and no `getenv`/`ZIG_CO_*` switch grows back; the format strings come from the call fact's `arg_literals`, so a call's extent is its own span and the four helpers' `fmt` is read at argument 1 |
| `source-ast` | `check-source-ast-bridge.sh` | the source-index bridge passes its own tests, whose baseline fixture pins the JSON shape the two lockstep gates read, the byte unit every span is expressed in, the two facts that cannot be inferred from a name (`is_zfn`, and the `!` of an inferred error set), and the synthetic container fact for a factory's returned literal; its runner refuses a compiler that is not this fork's (`0.15.2+ztask.`) by name, because the tool reads the `keyword_zfn` token tag a stock tokenizer does not have |
| `source-parsing` | `check-source-parsing.py` | no tool asks a Zig source-shape question by counting braces, anchoring a `fn` regex at column 0, ending a body at the next same-indent line, matching a `zfn` as text, or bounding a call by a fixed line window -- `docs/conventions.md` section 2.2 names `work/tools/source-ast/` for structure; the bridge itself and `lib/strip_comments.py` are the two tools whose subject is text |

The following tools are kept as on-demand checks and are not in the default gate set:

| tool | what it checks |
|---|---|
| `sweep-gate-teeth.sh` | source-reading gates still go red on doctored inputs, with their own wording; also checks that the source-ast bridge refuses a stock compiler and accepts this fork's version marker |
| `check-zfn-hidden-debug.py` | a lowered zfn's hidden triple carries no debug intrinsic or debug record in Debug or ReleaseSafe, while a named parameter in the same module keeps one |
| `check-branch-hint.py` | a lowered zfn keeps its source `@branchHint` weights and cold markers in the pre-optimization IR |
| `check-c-opt-flags.sh` | every `zig cc -O<level>` reaches Clang as that level (`-O4` as `-O3`), module modes map to ReleaseFast `-O3`, ReleaseSafe `-O2`, ReleaseSmall `-Os`, Debug `-O0`, and distinct spellings keep distinct object cache keys; run it after an upstream merge |

Also here: the two allowlists the gates read, and `testdata/` (the zon fixtures and the
`build-summary` fixture, located relative to the gate that reads them).

## lib/

| file | used by |
|---|---|
| `source-stamp.sh` | `work/build.sh` and the run engine: the source fingerprint that refuses a stale compiler (sourced) |
| `dir.sh` | every entry point and every gate that touches a directory: the repository root, the cache tree with its budgets and per-group `flock`s, `ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR`, run directories, scratch and stable working directories, `TMPDIR`, the run lock (sourced; one implementation of the layout contracts in `docs/conventions.md` §1, §4.1, §4.2) |
| `repo.py` | the Python tools: the repository root (walking up to `.git`), the `work/` path constants, and `anchor()` so no tool depends on the caller's working directory |
| `pins.py` | `gates/check-{live-across-suspend-reach,placement-reach,dispatch-shape,zcall-frame-transfer,zfn-abi-attrs,zfn-param-load,zfn-hidden-debug,branch-hint}.py`: run the corpus pins in a private log root and prove the run happened; the count gates also sum the counts they print |
| `strip_comments.py` | `instruments/spawn-result.py`: blank out the comments and string literals of Zig source while keeping every byte offset, so a line number found in the blanked text is the line in the file. The one question it answers is "what does this text say once prose is removed"; anything structural comes from `source-ast/` |

This is the leaf of the tree: every tool may import from here, and nothing here imports a tool,
which is why a module belongs here as soon as it is imported rather than run -- even with a single
caller today (`strip_comments.py`). Moving a helper next to its only caller would invert that: the next
caller, plausibly a gate asking the same source-level question, would have to import out of another
tool's directory.

Shell files here are kebab-case because they are sourced by path; the Python modules are
snake_case because they are imported by name, and a hyphen is not a legal identifier. That is why
`source-stamp.sh` and `strip_comments.py` are spelled differently on purpose.

## source-ast/

The bridge that lets a Python gate ask questions about Zig source without re-implementing a parser:
the compiler this tree built turns source into an index of spans and facts, and the client hands it
back as records.

| file | role |
|---|---|
| `zig_source_ast_cli.zig` | entry point: emits the span index and the fact records as one JSON document per invocation; a test refreshes the baseline under `ZIG_SOURCE_AST_ACCEPT_BASELINE=1`. The document states `span_unit: "byte"` once, because every `start`/`end` in it is a byte offset |
| `zig_source_ast_index.zig`, `zig_source_ast_facts.zig`, `zig_source_ast.zig` | the index (functions with `is_zfn`, `body_span`, `return_type_span` and their first parameter's type span or `anytype` flag, switches and their cases, loops with their repeating `body_span` and their `else` span, conditionals with their `then` body and their `else` span, return statements with the returned expression's span (`expr_span`, empty for a bare `return`) and their owning function, containers with their field window, returned anonymous containers in a separate array with a synthetic name and an owning function (so named children keep their paths), member declarations with their type, top-level declarations with `kind`/`is_import`, test declarations with their owner container (`null` at file scope), and the root container's fields, expression facts), the facts derived from it, and the shared plumbing. A branch is published as a span rather than as a depth, so nesting stays a containment question the consumer answers -- including the clauses that are easy to miss: a loop's `else` runs after the last iteration and an `else if` link lives inside the previous link's `else`, so each is one level. Conditionals are listed in source order even though the parser allocates an `else if` link before the statement that holds it. A call fact carries `arg_literals`: one `{span, complete}` per argument, giving the string literals that argument is built from and whether they are the whole argument or only its head before a `++` |
| `zig_source_ast_client.py` | what the gates import: `load_file`/`load_files`, `SourceText` (span slicing in the byte unit, plus `index`/`whole`/`line_of`), `find_container`, `fields_for_container`, `members_for_container`, `container_path`, `declarations`, and `anonymous_containers`/`containers_for_span_ownership` for span-based ownership |
| `air_facts.py`, `expression_facts.py` | the fact layer the lockstep and shape gates read (Air payload windows and extra-struct fields; expression shapes) |
| `run.sh` | builds and runs the bridge, and its tests; refuses any compiler whose parse release the baseline does not name |
| `testdata/` | the baseline input (it carries an em dash before every declaration, so a consumer slicing a decoded string by a byte offset reads text one character right and the fixture catches it, and a `zfn` with a `!T` return type, plus a factory returning an anonymous struct), the expected JSON, and a second input |

## instruments/

Read-only instruments: each answers one question about the tree or about a finished run, and says
so in its exit code when it cannot answer, or when the two numbers it was asked to reconcile
disagree. None of them writes; anything that writes belongs one level up (see Root tools).

| tool | how to run | produces |
|---|---|---|
| `frame-bytes.py` | `<run-dir>` from a per-case run made with `ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering"` | frame group totals, promotion reasons, the on-demand ratios (`locals-placement: total=… frame=…`, `register-value-placement: total=… frame=…`) and the slot-reuse ceiling (`frame_bytes - max_slot_bytes`; exits when the slot bytes disagree with the frame table) |
| `loop-census.py` | `[-jN] [--lost-from PRE_RUN_DIR] [RUN_DIR]` from a run made with `ZIG_CO_IR=pre` (or `opt`; add `ZIG_CO_ZFLAGS='-OReleaseFast'` for an optimization-level reading); add `ZIG_CO_NO_BATCH=1` for per-case modules, otherwise the case column is the batch unit | per lowered zfn, whether its CFG has a same-drive cycle at all (`print<cycles>`) and whether LoopInfo recognizes it (`print<loops>`), bucketed `straight` / `natural` / `lost`, each lost row carrying the cycle's size and loop-invariant instruction count; `--lost-from` follows a previous run's lost zfns into a later module pair and buckets them `lost` / `natural` / `gone` / `missing`; exits when the controls find no zfn or no cycle |
| `source-metrics.py` | `[FILE...] [--top N] [--max-code-lines N] [--max-nesting N] [--min-repeats N]` (default: the lowering pass source set) | per file, the own-line distribution over its functions (a nested function is counted once, so a generic type factory is not billed for the methods it holds), the longest bodies with their code-versus-comment split, the lines their `switch` arms spend on labels, their control nesting, and one row per finding: `long-body` (with the repeated callee that explains its length, when one clears `--min-repeats`) and `deep-nesting`. Extents, arms and nesting come from the AST bridge, so a body's size and depth are never guessed from indentation |
| `corpus-footprint.py` | `[RUN_DIR] [--root DIR]` from a per-case `ZIG_CO_NO_BATCH=1` run (defaults to the newest run under this repository) | the task head and the allocator size class added to the frame counts, plus the head-8 layout projection |
| `spawn-result.py` | `DIR [DIR...]` | the spawn target's return type against the unit's `ZTaskContext.Result` across a corpus; a candidate finder, so a hit needs the case compiled before it counts |
| `zir-union-layout.zig` | `./zig run --cache-dir work/tmp/scratch/tools-cache work/tools/instruments/zir-union-layout.zig` | the hidden safety tag's offset and width, the premise the ZIR lockstep invariant builds on (the byte dump includes uninitialized padding) |

## Root tools

One file each. `shape-matrix.py` is the shape suite's driver (`work/run-shape.sh` calls its `gen` and
`report` modes around the engine; `metrics` and `list` are run by hand), `gen-case-batches.py` is the
tests wrapper's plan/root generator, and the rest are run by hand only. What they write is what tells them apart, and it is also what a reader needs to know before
running one: nothing at this level only reads.

| tool | writes | how to run | result |
|---|---|---|---|
| `fetch-upstream-baseline.sh` | `.git-upstream`, outside the tree | `[--check] [-- <path>...]` | the baseline every divergence number is measured against: clones the pinned `0.15.2` tag when missing, repairs the two silent prerequisites (`core.bare`, missing index), and prints the diff totals |
| `rename-identifiers.py` | source files | `--file F --map old=new[,old=new...] [--scope-lines START:END] [--allow-merge]`, then `--verify-sweep old[,old...] [--except PREFIX]` | identifier renames with word boundaries and a round-trip proof per file (required by AGENTS.md) |
| `extract-declarations.py` | source files | `--manifest TSV [--apply]` | byte-exact declaration moves from a tab-separated manifest; top-level names come from the source index, tests from inclusive line spans, with an overlap and byte round-trip proof before any write (dry run by default) |
| `tidy-zig-layout.py` | the lowering pass source files | `[--root DIR] [--apply] [--check] [--tests-to-end] [--blank-lines] [--literal-types] [--unused-decls] [--literal-check] [-v]` | normalizes blank lines between top-level declarations, container functions (including methods written directly in a factory's returned anonymous struct), function-local containers (the introducing line comes from the indexed return statement of the function that declares the child, so a nested helper's own `return` is never mistaken for it), and a `@This()` self-reference and its field block, moves top-level `test` blocks to the end of the file, and rewrites a struct or array literal to the anonymous spelling (`var layout: SlotLayout = .{};` rather than `var layout = SlotLayout{};`), moving the type onto the declaration or dropping the copy the annotation already spells; it declines an inferred array length, a type declared in place, a type that disagrees with the annotation, and a type carrying a comment, and says why for each. `--unused-decls` reports file-scope declarations no reachable code references, `--literal-check` is the same detection for the literal rule (exit 1), and `--check` reports every pending layout rewrite and exits 1 without writing (the `source-layout` gate). The import block is dense: file-scope `@import` declarations (the index's `is_import` fact) and the names aliased from them, so a blank line inside it is reported, while an `@import` inside a container, function or `test` body leaves that declaration ordinary; a leading `//!` module doc is separated from the first entity by one blank line while a declaration's own `///` block keeps its attached position, attached comments travel with their declaration, and a dry run re-indexes the rewritten bytes to prove the second pass is empty before writing |
| `audit-pub-visibility.py` | the lowering pass source files | `[--facade PATH] [--refs DIR] [-v] [--apply]` | the `--apply` half of the `pub-visibility` gate: prints the declarations (functions, containers, root and nested consts/vars) and file-root `@This()` aliases the analysis finds surplus, and with `--apply` removes their `pub` token and re-audits the rewritten tree. A member fact counts only when its receiver resolves to the declaration, or when the receiver is a function-local binding and the shape is one Zig leaves untypeable here (a method called through an instance, or a member read off a local type alias); a receiver resolving to another declaration is not evidence. A nested declaration also needs an exposed owner container, and its own header does not expose it, so a `pub` inside a private helper container can be removed even when its bare name is common. A container that is also a root `const` is deduplicated so `--apply` removes one `pub` token |
| `gen-perf-probe.py` | `tests-probe/` | `deep LEVELS {buried,top,ordinary} [--width W]` / `suspend-point SUSPEND_POINTS` | the perf cost shapes, one probe per invocation: depth and wide-and-deep (`tests-probe/perf-deep-100-*`), suspend-point-dense (`tests-probe/perf-suspend-point-dense-100.zig`) |
| `shape-matrix.py` | `tests-shape/` | `gen` / `run` / `report` / `metrics` / `list` | the shape matrix: 12 call-site shapes × 13 result types of legal programs, all of which must pass (`docs/conventions.md` §2) |
| `gen-case-batches.py` | `tests/.z-batch-*.zig` and the run plan | `--check`, `--plan PATH`, `--gc`; `run-tests.sh` calls it before the engine | groups cases sharing one `ZTaskContext` contract into hidden batch roots, writes the `case -> unit -> run_arg` plan, and leaves everything it cannot prove compatible as a standalone case; the grouping key is the contract alone, so a unit may carry any number of cases; `--gc` also removes a temporary root left by an interrupted write |

The generator produced corpora that are now checked in. It is kept because each generated file
names the tool and the arguments that produced it: the shape is re-derived from the command instead
of taken on faith, which is what makes a checked-in corpus reviewable at all.

## Retired

Removed once the work they did was finished and the tree carried the result: the comment-translation
round, the mixed-zfn split, the dispatch measurement (superseded by the `dispatch-shape` gate), and
the maintenance sweeps nothing cited. The probe behind that reading went the same way once its reading
became a fixed row in the performance baseline. The deleted files' names stay in git; this list
records which questions are no longer answered by a tool, not how each one was spelled.
