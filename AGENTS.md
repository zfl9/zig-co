# Agent Directives & Engineering Guidelines

All contributors and automated agents must follow these rules. This file defines the core
engineering norms and serves as the entry point to `docs/conventions.md`, which owns the
repository-specific contracts: directory layout, scripts, commands, gates, caches and logs,
source architecture, concrete naming tables, and detailed procedures. **Read `docs/conventions.md`
before touching anything**, especially `work/`, `tests-*/`, or a gate. When the two files disagree,
`docs/conventions.md` wins.

---

## 1. Language & Communication

* **Bilingual Boundary:**
  * Chinese is reserved EXCLUSIVELY for direct conversation with the user and the fork's narrative
    documentation: the root `README.md` and files under `docs/`.
  * All other files -- source code, identifiers, inline comments, docstrings, system logs, commit
    messages, PR descriptions, branch names, research, tests, and tools -- MUST be written in clear,
    natural, technical English. No Chinese characters or non-English terminology.
  * Upstream-sourced files are English and stay that way. A file under `docs/` may quote an English
    artifact verbatim, but its prose follows the Chinese rule above.

---

## 2. Comments & Documentation Standards

* **Context, Intent, and Rationale ("Why", Not "What"):**
  * Do not restate self-explanatory code in comments. Comments exist to explain why a solution was
    chosen, document complex algorithm logic, explain non-obvious workarounds, or record critical
    architectural context.
* **Record Present State and Rationale, Never Change History:**
  * Files, comments, and docs state what is true now and why. Change history belongs to git, not to
    a hand-maintained second ledger. Apply the retention test: if deleting a sentence still leaves a
    reader acting correctly, it is history.
  * Dates survive only for measurement vintages, decision provenance, and corrections that prevent
    misreading. Complete rules and examples: `docs/conventions.md` §10.
* **Affirmative Definitions for Current Names:**
  * Define a term by its present role in one affirmative statement. Rejected spellings, aliases,
    and abandoned designs belong in git; cite one in reader-facing prose only when an existing
    artifact would otherwise be misread, and name that artifact in the same sentence.
  * Delete contrastive clauses (`not`, `rather than`, `instead of`, `never`) when the remaining text
    still states the current rule.
* **Minimal Cross-References (Necessary vs. Noise):**
  * Each document owns its subject and states what the reader needs directly. Add a reference only
    when the reader must consult the target for one of: (1) binding authority, (2) complete detail,
    (3) executable proof; name what the target supplies. Delete completeness links, "see also",
    reciprocal pointers, and pointers whose removal leaves the text fully actionable.
  * Place a necessary reference once at the end of the paragraph or section it serves (or in an
    index table), and do not repeat it. Index documents (`docs/README.md`, root `README.md`) own
    navigation; other documents do not double as indexes.
* **Eliminate Transient and Arbitrary Labels:**
  * Never use transient phase/version markers or temporal identifiers (`Phase 1`, `P2`, `v2_fix`)
    in code or comments. Temporary work carries a standard tag (`TODO:`, `FIXME:`, `HACK:`, `NOTE:`)
    with a clear technical description.
* **Tone and Phrasing:**
  * Use active verbs and imperative mood for function/method descriptions. Keep language precise
    and unambiguous; avoid archaic terms, obscure vocabulary, and over-engineered jargon.

---

## 3. Naming Conventions

* **Meaningful Names:** Names express intent without comments. Do not use cryptic or aggressive
  abbreviations (`usr_mgr`, `ret_val`, `proc_data`), and do not swing to redundant verbosity
  (`ConvertUserAuthenticationDataTransferObjectToDatabaseModelEntity`); prefer `user_manager`.
* **No Opaque Codenames:** Never use bare letter-number tags, incident or bug ordinals, or
  phase/stage labels in code, comments, docs, filenames, commit messages, branch names, or
  conversation. Name the thing by symptom and mechanism; cross-references use section names.
  Complete naming rules: `docs/conventions.md` §8.
* **Short Names Only in Local Scope:** Single-letter names are allowed for loop indices (`i`, `j`,
  `k`), well-known mathematical/domain notation (`x`, `y`, `r`, `w`), and brief error bindings
  (`err`, `e`).
* **Idiomatic Style:** Follow the language's casing convention (`snake_case` for C/Rust/Python,
  `camelCase`/`PascalCase` for Go/TypeScript/Java).

---

## 4. Code Maintenance & Integrity

* **Surgical Modifications:** Keep edits minimal and focused on the requested task. Do not touch
  unrelated code or reformat untouched files. Always verify boundary conditions, lifecycle
  allocations, and failure paths when refactoring.
* **Const and Pointer Casts:** Forbid `@constCast` and casts that discard const; the sole exception
  is a documented contract-based recovery whose complete rule and repository reference case are in
  `docs/conventions.md` §7. Prefer `@alignCast(@fieldParentPtr(...))` over
  `@alignCast(@ptrCast(...))`: the field offset is comptime-known and may be nonzero.

---

## 5. Git & Commit Guidelines

* **Imperative Commit Messages:** Use `<type>(<scope>): <short imperative description>`, where the
  description completes "If applied, this commit will...".
* **Respect the Shared Working Tree:** Other agents and human sessions edit this checkout
  concurrently, often with uncommitted changes. Never use tree-wide destructive or staging commands
  (`git add -A`, `git commit -a`, bare `git stash`, `git reset --hard`, `git checkout .`,
  `git clean`). Before every commit, read `git status --short` to separate your work from others'
  and stage only your own named paths. Rewriting unpushed commits is allowed; never rewrite pushed
  history.
* **Commit as You Finish:** Land each self-contained change as its own commit, state in the message
  how far it was verified, and remove temporary files first. Complete git procedures and hunk-level
  conflict handling: `docs/conventions.md` §5.

---

## 6. Agent Workflow Rules

1. **Verify Before Execution:** Inspect existing patterns and conventions in the target directory
   before writing code; understand how and why the code is shaped that way.
2. **Review Diffs:** After editing, read every hunk of `git diff` and confirm no language, naming, or
   formatting violations and no unrelated changes slipped in.
3. **Tests Are Specification:** A legitimate failing test indicts the product, not the test. Never
   rewrite expectations to match implementation behavior; suspect implementation first. Changing
   what a test pins requires a user-confirmed product decision or an articulated reason the test is
   stale. Precedence: spec (`docs/z-spec.md`) > pinned tests > implementation. When the spec mandates
   a behavior, a test pinning anything else is stale by definition; never "fix" the product to
   satisfy it.
4. **Rename Identifiers With the Tool:** Use `work/rename-identifiers.py` for every identifier
   rename; never use ad-hoc search-and-replace scripts. Complete workflow and verification:
   `docs/conventions.md` §8.10.
