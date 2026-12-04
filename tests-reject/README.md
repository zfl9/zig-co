# tests-reject -- expected compile-rejection set (scanned by run-reject.sh)

Each file is a rejection case that fails **by design**: gracefully rejected by a z-extension guard
at compile time (verdict REJECT counts as green), **not a bug**. A compiler crash (panic/assert)
counts as CRASH (zero tolerance).

> Contrast: `tests-bug/` = genuine booked bug exhibits (wrong values/crashes; promote to tests/
> once fixed); `tests/` = positive cases (must carry strict assertions). Triage verdicts live in
> `docs/conventions.md` §3.

## Annotation convention (upstream zig compile_errors style)

Each file declares its expected rejections as one or more column-0 `// error: <reason>` lines
(the first such line is the file's first comment line by convention; order does not matter and a
case may document several meaningful diagnostics). Free-form follow-up comments may follow
(root-cause derivation, feasibility assessment, alternatives). Each file carries its own
expectation; it never depends on directory-name semantics. Cascades that only appear after error
recovery (e.g. the z lowering z-instruction backstop) are deliberately **not** annotated.

There is no central disposition table: the per-file headers name the symptom and the reason, and
`work/tools/gates/check-guard-coverage.py` checks that every guard message is pinned by a case or listed
in its allowlist. `ls` is the listing.

## Helper modules

`lib/` holds modules imported by cases (today: `nonpub-zfn.zig` for zfor and `nonpub.zig` for
ordinary `for`); both declare a cross-file `next` that is not `pub`.
The engine scans only top-level `*.zig`, and the annotation gate reads the same set, so a helper is
not a case: it carries no `// error:` annotation and is never run. Keep such modules here so the
directory listing stays the case list; a helper placed among the cases would be compiled as one.

## Upstream-owned async remains (0 files)

The retired `rej-async-*` group pinned **upstream** behavior, not a z-extension guard, and four of
its six `// error:` annotations did not match the actual first error. The fork inherits upstream
state rather than deleting it: no upstream file is deleted (D=0), and no deleted line in the
compiler tree mentions async/await/anyframe/frame/suspend, so do not reintroduce cases here:
upstream parity is not this suite's subject.

## Submission discipline

New negative cases: must carry `// error:` annotation line(s) + follow-up comments explaining the
root cause; run `./work/run-reject.sh` to confirm the rejection is graceful (REJECT, never CRASH),
then land with the closeout commit.

`./work/gates.sh` runs `./work/tools/gates/check-reject-annotations.py` automatically against
the transcript it just produced, so the suite is red when an annotation no longer matches the
compiler output. Each `// error:` line must be produced by a distinct log error line; order is
irrelevant; uncovered cascades are reported as a count without failing the check.
