# tests-reject -- expected compile-rejection set (run-reject.sh)

`tests-reject/` pins compile-time rejections. Each top-level `.zig` file is a rejection case that
a guard rejects gracefully with its annotated diagnostic: verdict REJECT counts as green, and a
compiler crash (panic/assert) counts as CRASH with zero tolerance. `./work/run-reject.sh [kw...]`
runs the suite.

## Annotation convention (upstream zig compile_errors style)

Each file declares its expected rejections as one or more column-0 `// error: <reason>` lines
(the first such line is the file's first comment line by convention; order does not matter and a
case may document several meaningful diagnostics). Free-form follow-up comments may follow
(root-cause derivation, feasibility assessment, alternatives). Each file carries its own
expectation; it never depends on directory-name semantics. Cascades that only appear after error
recovery (e.g. the z lowering z-instruction backstop) are deliberately **not** annotated.

There is no central disposition table: the per-file headers name the symptom and the reason, and
`work/gates/check-guard-coverage.py` checks that every guard message is pinned by a case or listed
in its allowlist. `ls` is the listing.

## Helper modules

`lib/` holds modules imported by cases: `zfor-private-next.zig` (for `zfor`) and
`for-private-next.zig` (for ordinary `for`); both declare a cross-file `next` that is not `pub`. The engine scans only
top-level `*.zig`, and the annotation gate reads the same set, so a helper is not a case: it carries
no `// error:` annotation and is never run. Keep such modules here so the directory listing stays
the case list; a helper placed among the cases would be compiled as one.

## Submission discipline

New negative cases carry `// error:` annotation line(s) plus follow-up comments explaining the root
cause. Run `./work/run-reject.sh` to confirm the rejection is graceful (REJECT, never CRASH).

`./work/gates.sh` runs `./work/gates/check-reject-annotations.py` automatically against the
`work/log/run-reject` transcript, so the gate is red when an annotation no longer matches the
compiler output. Each `// error:` line must be produced by a distinct log error line; order is
irrelevant; uncovered cascades are reported as a count without failing the check.
