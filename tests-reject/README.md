# tests-reject -- expected compile-rejection suite

`tests-reject/` pins compile-time rejections. Each top-level `.zig` file is a rejection case that
a guard rejects gracefully with its annotated diagnostic: verdict `REJECT` counts as green, and a
compiler crash (panic/assert) counts as `CRASH` with zero tolerance. `./work/run-reject.sh [kw...]`
runs the suite.

## Annotation convention (upstream zig compile_errors style)

Each file declares its expected rejections as one or more column-0 `// error: <reason>` lines.
The first such line is the file's first comment line by convention; order is irrelevant, and a
case may document several meaningful diagnostics. Free-form follow-up comments may follow
(root-cause derivation, feasibility assessment, alternatives). Each file carries its own
expectation independently of directory-name semantics. Only direct diagnostics are annotated;
cascades that appear after error recovery (e.g. the z lowering z-instruction backstop) stay
unannotated.

The per-file headers are the disposition record: they name the symptom and the reason, and
`work/gates/check-guard-coverage.py` checks that every guard message is pinned by a case or listed
in its allowlist. `ls` lists the case files.

## Helper modules

`lib/` holds modules imported by cases: `zfor-private-next.zig` (for `zfor`) and
`for-private-next.zig` (for ordinary `for`); both declare a cross-file `next` without `pub`.
The engine scans only top-level `*.zig` and the annotation gate reads the same set, so helpers
stay out of the case set: they carry no `// error:` annotation and run only when a case imports
them. Keep such modules here so the directory listing stays the case list; a helper placed among
the cases would compile as a rejection case.

## Submission discipline

New negative cases carry `// error:` annotation lines plus follow-up comments explaining the root
cause. Run `./work/run-reject.sh` to confirm every case reports `REJECT` and none reports `CRASH`.

`./work/gates.sh` runs `./work/gates/check-reject-annotations.py` automatically against the
`work/log/run-reject` transcript, so the gate turns red when an annotation no longer matches the
compiler output. Each `// error:` line must match a distinct log error line; uncovered cascades
are reported as a count, and only mismatched or stale annotations fail the check.
