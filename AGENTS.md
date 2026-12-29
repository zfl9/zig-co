# Agent Directives & Engineering Guidelines

All contributors and automated agents must follow these rules. This file defines the core
engineering norms and is the entry point to `docs/conventions.md`, which owns the
repository-specific contracts: directory layout, scripts, commands, gates, caches and logs,
source architecture, concrete naming tables, and detailed procedures. **Read `docs/conventions.md`
before editing any file**, especially `work/`, `tests-*/`, or a gate. When the two files disagree,
`docs/conventions.md` governs.

---

## 1. Language & Communication

* **Language Boundary:**
  * Chinese is reserved exclusively for direct conversation with the user and the fork's narrative
    documentation: the root `README.md` and files under `docs/`.
  * All other files -- source code, identifiers, inline comments, docstrings, system logs, commit
    messages, PR descriptions, branch names, research, tests, and tools -- MUST be written in clear,
    natural, technical English; Chinese characters and non-English prose are not allowed.
  * Upstream-sourced files are English and stay that way. A file under `docs/` may quote an English
    artifact verbatim, but its surrounding prose follows the rule above.

---

## 2. Comments & Prose

* **Explain Why, Not What:**
  * Do not restate self-explanatory code in comments. Use comments to explain why a solution was
    chosen, document complex algorithms, record non-obvious workarounds, or capture critical
    architectural context.
* **Write Precise, Active Prose:**
  * Use active verbs and imperative mood for function and method descriptions. Keep language precise
    and unambiguous; avoid archaic terms, obscure vocabulary, and over-engineered jargon.

---

## 3. Documentation

* **State the Present, Not the History:**
  * Documents and comments state what is true now and why. Change history belongs to git, not to a
    hand-maintained second ledger. Retention test: if deleting a sentence still leaves a reader able
    to act correctly, it is history.
  * Dates are allowed only for measurement vintages, decision provenance, and corrections that
    prevent misreading. Complete rules and examples: `docs/conventions.md` §10.
* **Define Current Names Affirmatively:**
  * Define each term by its present role in one affirmative statement. Rejected spellings, aliases,
    and abandoned designs belong in git; cite one in reader-facing prose only when an existing
    artifact would otherwise be misread, and name that artifact in the same sentence.
  * Omit contrastive clauses (`not`, `rather than`, `instead of`, `never`) when the remaining text
    still states the current rule.
* **Give Each Document One Subject:**
  * Every document has a defined responsibility and contains only material belonging to it. Each rule,
    fact, or decision has one authoritative location; other documents state only the conclusion
    their reader needs and do not repeat the full explanation, enumeration, or derivation.
  * Move material that belongs elsewhere to its owner; the original location keeps at most the
    required conclusion or reference. Duplicated explanations are defects because they drift into
    competing authorities.
  * Write concise, coherent prose: remove repetition and text that adds no information, while
    preserving every contract, invariant, rationale, criterion, example, and measurement needed to
    act correctly.
* **Keep Cross-References Minimal:**
  * Each document owns its subject and states what the reader needs directly. Add a reference only
    when the reader must consult the target for one of: (1) binding authority, (2) complete detail,
    (3) executable proof; name what the target supplies. Delete completeness links, "see also"
    links, reciprocal pointers, and pointers whose removal leaves the text fully actionable.
  * Place a necessary reference once at the end of the paragraph or section it serves (or in an
    index table), and do not repeat it. Index documents (`docs/README.md`, root `README.md`) own
    navigation; other documents do not double as indexes.

---

## 4. Naming Conventions

* **Use Meaningful Names:** Names must express intent without requiring comments. Avoid cryptic or
  ad hoc abbreviations (`usr_mgr`, `ret_val`, `proc_data`) and redundant verbosity
  (`ConvertUserAuthenticationDataTransferObjectToDatabaseModelEntity`); prefer `user_manager`.
* **Avoid Transient Labels:** Never use transient phase/version markers or temporal identifiers
  (`Phase 1`, `P2`, `v2_fix`) in code or comments. Unfinished or deferred work must use a standard
  tag (`TODO:`, `FIXME:`, `HACK:`, `NOTE:`) with a clear technical description.
* **Reject Opaque Codenames:** Never use bare letter-number tags or incident/bug ordinals in code,
  comments, docs, filenames, commit messages, branch names, or conversation. Name the thing by
  symptom and mechanism; cross-references use section names. Complete naming rules:
  `docs/conventions.md` §8.
* **Reserve Single-Letter Names for Trivial Scopes:** Single-letter names are allowed for loop
  indices (`i`, `j`, `k`), established mathematical or domain notation (`x`, `y`, `r`, `w`), and
  brief error bindings (`err`, `e`).
* **Follow Idiomatic Casing:** Use the language's native casing conventions (`snake_case`,
  `camelCase`, `PascalCase`, depending on the language and identifier kind).

---

## 5. Git & Commit Guidelines

* **Imperative Commit Messages:** Use `<type>(<scope>): <short imperative description>`, where the
  description completes "If applied, this commit will...".
* **Respect the Shared Working Tree:** Other agents and human sessions edit this checkout
  concurrently, often leaving uncommitted changes. Never use tree-wide destructive or staging
  commands (`git add -A`, `git commit -a`, bare `git stash`, `git reset --hard`, `git checkout .`,
  `git clean`). Before every commit, inspect `git status --short` to distinguish your changes from
  others', and stage only your own named paths. Rewriting unpushed commits is allowed; never rewrite
  pushed history.
* **Commit Incrementally:** Land each self-contained change as its own commit, state in the commit
  message how far it was verified, and remove temporary files before committing. Complete git
  procedures and hunk-level conflict handling: `docs/conventions.md` §5.

---

## 6. Agent Workflow Rules

1. **Keep Edits Surgical:** Keep changes minimal and scoped to the requested task. Do not touch
   unrelated code or reformat untouched files. When refactoring, verify boundary conditions,
   lifecycle allocations, and failure paths.
2. **Verify Before Editing:** Inspect existing patterns and conventions in the target directory
   before writing code; understand how and why the code is shaped that way.
3. **Review Every Diff Hunk:** After editing, read all of `git diff` and confirm every hunk is
   intentional, compliant with language, naming, and formatting rules, and free of unrelated changes.
4. **Treat Tests as Specification:** A legitimate failing test indicts the product, not the test.
   When implementation and test disagree, suspect the implementation first; never rewrite
   expectations to match current behavior. Changing what a test pins requires either a user-confirmed
   product decision or a concrete reason the test is stale, presented to the user before editing.
   Precedence: `docs/z-spec.md` > pinned tests > implementation. When the spec mandates a behavior, a
   test pinning anything else is stale by definition; never change the product to satisfy it.
5. **Rename Identifiers With the Tool:** Use `work/rename-identifiers.py` for every identifier
   rename; never use ad-hoc search-and-replace scripts. Complete workflow and verification:
   `docs/conventions.md` §8.10.
