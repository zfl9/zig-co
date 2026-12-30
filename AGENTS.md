# Agent Directives & Engineering Guidelines

All contributors and automated agents must follow these rules. This file defines the core
engineering norms; the repository documents indexed by `docs/README.md` own the repository-specific
contracts. **Read `docs/README.md` and the applicable documents before editing any file.** When this
file disagrees with a repository document, the repository document governs.

---

## 1. Language Policy

* **Chinese Scope:** Chinese is reserved exclusively for direct conversation with the user and the
  fork's narrative documentation: the root `README.md` and files under `docs/`.
* **English Scope:** All other files -- source code, identifiers, inline comments, docstrings,
  system logs, commit messages, PR descriptions, branch names, research, tests, and tools -- must be
  written in clear, natural, technical English; Chinese characters and non-English prose are not
  allowed.
* **Upstream Sources:** Upstream-sourced files are English and stay that way. A file under `docs/`
  may quote an English artifact verbatim while keeping Chinese prose around it.
* **Technical Terms in Chinese Prose:** In Chinese docs and direct conversation, use the standard
  Chinese term when one exists. Otherwise keep the English term, matching the code's terminology;
  repository-specific names stay in English. Do not coin literal translations.

---

## 2. Comments & Prose

* **Explain Why, Not What:** Do not restate self-explanatory code in comments. Use comments to
  explain why a solution was chosen, document complex algorithms, record non-obvious workarounds, or
  capture critical architectural context.
* **Write Clear, Concise, Active Prose:** Use active verbs and imperative mood for function and
  method descriptions. State one main point per sentence or paragraph; keep pronouns, conditions,
  and quantifiers unambiguous; and split dense multi-clause sentences without losing logical
  relations. Prefer concrete, direct wording over filler, hedging, archaic or obscure vocabulary,
  and unnecessary jargon. Delete repetition and text that adds no information while preserving
  every contract, invariant, criterion, rationale, example, and measurement needed to act correctly.

---

## 3. Documentation

* **State the Present, Not the History:** Documents and comments state what is true now and why;
  change history belongs to git, not to a hand-maintained second ledger. Apply the retention test: if
  a sentence can be deleted without preventing a reader from acting correctly, it is history. Dates
  are allowed only for measurement vintages, decision provenance, and corrections that prevent
  misreading.
* **Define Current Names Affirmatively:** Define each term by its present role in one affirmative
  statement. Rejected spellings, aliases, and abandoned designs belong in git; cite such a name in
  reader-facing prose only when an existing artifact would otherwise be misread, and name that
  artifact in the same sentence. Omit contrastive clauses (`not`, `rather than`, `instead of`,
  `never`) when the remaining text still states the current rule.
* **Give Each Document One Subject:** Every document has a defined responsibility and contains only
  material belonging to it; each rule, fact, or decision has one authoritative location, and other
  documents state only the conclusion their reader needs without repeating the full explanation,
  enumeration, or derivation. Move material that belongs elsewhere to its owner, keeping at most the
  required conclusion or reference at the original location; duplicated explanations drift into
  competing authorities.
* **Keep Cross-References Minimal:** Each document owns its subject and states what the reader needs
  directly. Add a reference only when the reader must consult the target for binding authority,
  complete detail, or executable proof, and name what the target supplies; delete links added only
  for completeness, "see also" links, reciprocal pointers, and pointers whose removal leaves the
  text fully actionable. Place a necessary reference once at the end of the paragraph or section it
  serves (or in an index table), and do not repeat it. Index documents (`docs/README.md`, root
  `README.md`) own navigation; other documents do not double as indexes.
* **Format for Readability:** Use descriptive headings that state the topic directly, lead each
  section with its rule or conclusion, and keep paragraphs focused. Use lists for parallel rules
  or steps, tables for comparisons across repeated fields, and code formatting consistently.
  Reserve emphasis for key conclusions or labels, and break lines at sentence or clause
  boundaries.

---

## 4. Naming Conventions

* **Use Meaningful Names:** Names must express intent without requiring comments. Avoid cryptic or
  ad hoc abbreviations (`usr_mgr`, `ret_val`, `proc_data`) and redundant verbosity
  (`ConvertUserAuthenticationDataTransferObjectToDatabaseModelEntity`); prefer `user_manager`.
* **Avoid Transient Labels:** Never use transient phase/version markers or temporal identifiers
  (`Phase 1`, `P2`, `v2_fix`) in code, comments, docs, filenames, or commits. Unfinished or deferred
  work must be marked with a standard tag (`TODO:`, `FIXME:`, `HACK:`, `NOTE:`) and a clear
  technical description.
* **Reject Opaque Codenames:** Never use opaque letter-number tags or incident/bug ordinals in code,
  comments, docs, filenames, commit messages, branch names, or conversation. Name the thing by
  symptom and mechanism; cross-references use section names.
* **Reserve Single-Letter Names for Trivial Scopes:** Use single-letter names only for loop indices
  (`i`, `j`, `k`) and established mathematical or domain notation (`x`, `y`, `r`, `w`); brief
  error bindings use `e` or `err`.
* **Follow Idiomatic Casing:** Use the language's native casing conventions (`snake_case`,
  `camelCase`, `PascalCase`, depending on the language and identifier kind).

---

## 5. Git & Commit Guidelines

* **Imperative Commit Messages:** Use `<type>(<scope>): <short imperative description>`, where the
  description completes the sentence "If applied, this commit will...".
* **Respect the Shared Working Tree:** Other agents and human sessions edit this checkout
  concurrently, often leaving uncommitted changes. Never use tree-wide destructive or staging
  commands (`git add -A`, `git commit -a`, bare `git stash`, `git reset --hard`, `git checkout .`,
  `git clean`). Before every commit, inspect `git status --short` to distinguish your changes from
  others', and stage only your own named paths. Rewriting unpushed commits is allowed; never rewrite
  pushed history.
* **Commit Incrementally:** Land each self-contained change as its own commit, state in the commit
  message how far it was verified, and remove temporary files before committing.

---

## 6. Agent Workflow Rules

* **Clarify Before Acting:** When the goal or scope is unclear, the request admits
  materially different interpretations, or a decision involves a significant tradeoff or
  contract change, explain the ambiguity or tradeoff, propose a recommended course of
  action, and confirm with the user before acting. Do not choose an interpretation or
  tradeoff unilaterally.
* **Keep Edits Surgical:** Limit changes to those required by the requested task. Do not modify
  unrelated code or reformat untouched files. When refactoring, check boundary conditions, ownership,
  lifetimes, and failure paths.
* **Understand Before Editing:** Read the surrounding code and applicable repository conventions before
  editing; understand how the implementation works and why it has its current shape.
* **Review Every Diff Hunk:** After editing, read every hunk of `git diff` and confirm that each
  change is intentional, conforms to the language, naming, and formatting rules, and is scoped to
  the task.
* **Treat Tests as Specification:** When implementation and tests disagree, suspect the
  implementation first; never rewrite test expectations to match current behavior. To change what a
  test pins, either confirm the product decision with the user or present the user with a concrete
  reason the test is stale. Precedence: `docs/z-spec.md` > pinned tests > implementation. If the
  spec mandates a behavior that a test contradicts, the test is stale by definition; never change
  the implementation to satisfy it.
* **Rename Identifiers With the Tool:** Route every identifier rename through
  `work/rename-identifiers.py`; never use ad-hoc search-and-replace scripts.
