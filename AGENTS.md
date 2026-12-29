# Agent Directives & Engineering Guidelines

This repository enforces strict engineering standards aligned with top-tier open-source projects. All AI agents, automated tools, and contributors must strictly adhere to the following directives when operating within this codebase.

**Read `docs/conventions.md` before touching anything.** It is the binding statement of what this
repository is and why: the directory layout contract, the build and test discipline, the log, cache
and temp-tree contracts, and the script conventions. This file states what a contributor must do;
`docs/conventions.md` states the shape those rules serve, down to which directory a tool may write
and which environment variable names it may use. Editing `work/`, `tests-*/`, or a gate without
having read it is the standard way a change lands that looks correct and violates three contracts.
When the two files appear to disagree, `docs/conventions.md` wins and this file has a bug.

---

## 1. Language & Communication Protocols

* **Codebase Language (Strictly English Only):**
  * All source code, identifiers, inline comments, docstrings, system logs, commit messages, PR descriptions, and branch names MUST be written entirely in clear, natural, and technical English.
  * No Chinese characters, unicode text, or non-English terminology are allowed anywhere within source code files.
* **Bilingual Boundary (Chinese Scope):**
  * Chinese is reserved EXCLUSIVELY for:
    1. Direct conversational interactions with the user in the agent chat interface.
    2. The fork's own narrative documentation: the root `README.md` and every file under `docs/`.
       These describe the fork to its author, which is why they are written in the author's language;
       anything a reader of the *compiler* reads stays English.
  * Upstream-sourced files are English and stay that way, including the copies kept at
    `README-upstream.md` and `.github-upstream/`. A file under `docs/` that quotes or explains an
    English artifact may quote it verbatim, but the prose around it follows the rule above.

---

## 2. Comments & Documentation Standards

* **Focus on Context, Intent, and Rationale ("Why", Not "What"):**
  * Do NOT write redundant comments that merely restate self-explanatory code (e.g., avoid `i++; // increment i`). This creates visual noise.
  * Comments must clarify **WHY** a particular solution was chosen, document **complex algorithmic logic**, explain **non-obvious workarounds**, or provide crucial **architectural context**.
* **Record Present State and Rationale, Never Change History:**
  * A file -- code, comment, or document -- states what is true now and why it is that way. What changed, when, in which commit, and how many sites were converted are facts about the revision history. Git stores them; a copy inside the file is a second ledger, maintained by hand, that goes stale at the next edit and then actively misleads.
  * Write the rule, the invariant, and the reasoning that makes them necessary. Do not narrate the route that arrived at them. "Counts are call sites as of 2026-10-20" is a measurement vintage and stays; "re-measured on 2026-09-22 after the flat-emitter closeout" is a changelog entry and belongs in the commit message.
  * Retention test, applied before writing: if the sentence were deleted, would a reader still act correctly? If yes, it is history. If no, it is state or rationale, and it stays. A change record fails this test because the reader needs the current rule, not the sequence that produced it.
  * Exactly three kinds of date survive it. A **measurement vintage**, because a number without its date cannot be trusted. A **decision's authority** ("ruled by the user on 2026-10-20"), because git records the commit, not who approved the rule. And a **correction that prevents misreading** ("superseded on 2026-09-19: the earlier shape was X"), because without it a reader implements the rule it replaced. Provenance of a ruling is not a narrative of how the ruling was reached.
* **Affirmative Definitions for Current Names:**
  * Define every term by its present role in a single affirmative statement. Write for a reader with no knowledge of earlier drafts; the current contract supplies all needed context.
  * Superseded spellings, rejected aliases, and abandoned designs belong in revision history. Cite one in reader-facing prose only when an existing artifact would otherwise be misread, and name that artifact in the same sentence.
  * Omit contrastive clauses that pair a definition with a rejected name. The rejected half adds no rule; keep it in the commit message or in a maintained naming-review record under `docs/discussions/**`.
  * Retention test: delete each clause introduced by `not`, `rather than`, `instead of`, or `never`. If the remaining text still conveys the same current rule, the deleted clause was noise.
* **Minimal Cross-References (Necessary vs. Noise):**
  * Each document owns its subject and presents the information its reader needs directly: a reader must be able to act on the text in front of them without following a chain of references. When a rule is owned elsewhere, state the needed conclusion here and point to the owner only when the reader must consult it. When the current context already states the rule, conclusion, or constraint, do not append a pointer to another file; the pointer adds no information.
  * Add a reference only when the reader must consult the target to act or verify, and name what the target supplies. A reference is necessary only when it provides one of:
    1. **Binding authority**: the spec, contract, or precedence rule governing a summary;
    2. **Complete detail**: the full list, derivation, measurement, or edge cases this document intentionally does not carry;
    3. **Executable proof**: the command, gate, test, or fixture that verifies the rule.
  * Everything else is noise: completeness links, "see also", reciprocal pointers, pointers that repeat information already available in the current context, and pointers whose removal leaves the sentence fully actionable. Delete them. Do not use a reference to decorate a rule or to substitute for stating the rule in the document that owns it.
  * Place a necessary reference once, at the end of the paragraph or section it serves (or in an index/table with one entry per target), and state the target's role (for example, "complete rejection list in `...`" or "commands in `...`"). Do not repeat the same pointer in every paragraph, and do not echo a pointer in both directions unless each direction serves a distinct reader action.
  * Index documents (`docs/README.md` and the root `README.md`) own navigation. Other documents do not double as indexes or inventories of related files.
* **Eliminate Transient and Arbitrary Labels:**
  * NEVER include transient phase/version markers or temporal identifiers in code or comments (e.g., `Phase 1`, `P2`, `Stage 3`, `v2_fix`, `Temp feature`).
  * Temporary tasks or deferred work must follow standard tags (`TODO:`, `FIXME:`, `HACK:`, `NOTE:`) accompanied by clear technical descriptions.
* **Tone and Phrasing:**
  * Use active verbs and imperative mood for function/method descriptions (e.g., `Fetch user session from cache` rather than `This function fetches...`).
  * Keep language precise, clear, and unambiguous. Avoid archaic terms, obscure vocabulary, or over-engineered jargon.

---

## 3. Naming Conventions & Abbreviation Rules

* **Meaningful and Self-Descriptive Identifiers:**
  * Use clear, semantic names that express intent without requiring comments.
  * Strictly forbid arbitrary, cryptic, or overly aggressive abbreviations (e.g., do NOT use `usr_mgr`, `chk_auth`, `ret_val`, `proc_data`, `idx_map`).
* **No Opaque Process Codenames:**
  * NEVER use bare letter-number tags (`G6`, `item 18`, `L2b`, `B1`, `V75`, `R3`), incident ordinals (`坑 14`, `pit 14`, `bug #7`), or phase/stage labels in code, comments, docs, filenames, commit messages, branch names, or conversation.
  * An ordinal means something only to whoever kept the counter. A reader who arrives later cannot decode it, and the counter's list is itself history that git already holds. Cite the incident by what it was -- the symptom and its mechanism -- and a reader needs no lookup table.
  * Name the thing instead: symptom + mechanism + case filename (e.g., `cancel rollback skipping user defer`). Cross-references use section names in parentheses after the real name, never a bare number.
  * `docs/discussions/**` is maintained, not frozen: mechanism, terminology, paths and code
    references follow the current tree in the same change. Measurement readings keep their water
    line; do not rewrite a dated reading into today's numbers.
* **Exceptions for Single-Letter/Short Names:**
  * Ultra-short or single-letter names are ONLY allowed in trivial, localized scopes:
    * Loop counters and array indices (`i`, `j`, `k`).
    * Well-known idiomatic mathematical or domain contexts (e.g., `x`, `y` for coordinates, `r`, `w` for reader/writer in restricted blocks).
    * Exception instances in error-handling blocks (`err` or `e` if extremely brief).
* **Avoid Over-Engineering (Balanced Length):**
  * Do NOT swing to the opposite extreme by creating excessively verbose or redundant identifiers (e.g., avoid `ConvertUserAuthenticationDataTransferObjectToDatabaseModelEntity`).
  * Strike a natural balance: prefer `user_manager` over `um` or `system_user_account_manager_instance`.
* **Idiomatic Style:**
  * Strictly conform to language-native casing conventions (e.g., `snake_case` for C/Rust/Python, `camelCase`/`PascalCase` for Go/TypeScript/Java).

---

## 4. Code Maintenance & Integrity

* **Surgical Modifications:**
  * Keep edits minimal and focused strictly on the requested task. Do not touch unrelated code or reformat untouched files to avoid noisy diffs.
  * Always verify boundary conditions, lifecycle allocations, and failure paths when refactoring.

* **Casts:**
  * Forbid `@constCast`. The compiler's const qualifier is a promise the callee cannot verify, and a cast that discards it silently converts a bug into undefined behaviour. `@fieldParentPtr` and `@ptrCast` refuse to discard const for the same reason; do not work around them.
  * The sole sanctioned exception is a contract-based recovery, where the value's membership in a mutable outer object is a documented precondition of the API that performs the cast -- the way C's `container_of` does. Such a cast lives in exactly one place, carries its precondition in the doc comment, and states what makes the value mutable (`Task.from_ctx` is the reference case: the argument must be a live task's `ctx` field, and `@spawn` allocated that head). Anywhere else, the answer is a `*const` parameter and a `*const` result.
  * Prefer `@alignCast(@fieldParentPtr(...))` over `@alignCast(@ptrCast(...))`: the field's offset is comptime-known and may be nonzero, so a `@ptrCast` produces a pointer into the wrong bytes while still compiling.

---

## 5. Git & Commit Guidelines

* **Imperative Commit Messages:**
  * Structure commit messages as: `<type>(<scope>): <short imperative description>` (e.g., `feat(auth): implement token refresh strategy`, `fix(net): resolve socket leak on sudden disconnect`).
  * The description line must complete the sentence: *"If applied, this commit will..."*
* **Assume the working tree is shared.** Other agents and human sessions edit this checkout concurrently, and
their work is frequently **uncommitted**. That makes `git add -A`, `git commit -a`, bare `git stash`,
`git reset --hard`, `git checkout .` and `git clean` destructive in a way no later command can undo: they
discard an entire in-flight session, and once git has garbage-collected the blobs `git fsck` cannot recover
them. Commit by naming your own paths (`git add <path>...`), read `git diff --cached --stat` before every
commit, and check `git status --short` to sort each entry into "mine" and "not mine" first. Rewriting
unpushed commits (`--amend`, `rebase`) is fine and often correct; rewriting pushed ones never is. Full rules,
including how to separate your hunks from someone else's inside one file, are in `docs/conventions.md` §5.1
and §5.3.
* **Commit as you finish, not at the end.** Work kept only in the working tree is the most fragile thing in
the repository: one `reset --hard` or `clean` from a neighbouring session erases it for good. Land each
change as its own commit as soon as it holds together — a one-line doc fix and a single teeth case both
deserve their own commit — and say in the message how far it was verified rather than implying the full
suite ran. A commit moves the work into the object store, which is the only part of the repository a
concurrent `reset` cannot touch. See `docs/conventions.md` §5.2.

---

## 6. Agent Workflow Rules

1. **Verify Before Execution:** Inspect existing code patterns and architectural conventions in the target directory before writing new code. Take the time to understand how the code actually works and why it is shaped that way; an edit made before the logic is clear looks plausible while breaking something the reading would have caught. Rushing is the failure mode this rule exists to prevent.
2. **Review Diffs:** Run `git diff` after editing and read every hunk before finalizing, checking that no forbidden abbreviations, non-compliant language (e.g., accidental Chinese comments), phase markers, or opaque process codenames (see Naming Conventions) have leaked into code files, and that nothing beyond the requested task moved. A diff nobody read is a change nobody reviewed.
3. **Tests Are Specification:** A legitimate test that fails indicts the product, never the test. Do NOT rewrite test expectations to match current implementation behavior; doing so destroys evidence. When implementation and test disagree, suspect implementation first. Changing what a test pins requires either a user-confirmed product decision or an articulated reason the test itself is stale (e.g., a superseded spec cited with in-code references and blessed counter-cases), presented to the user before editing. Precedence is explicit: the spec document (`docs/z-spec.md`) outranks pinned tests, which outrank the implementation. When the spec mandates a behavior (e.g. a compile error), a test pinning anything else is stale by definition - never "fix" the product to satisfy it (lesson from the empty-zfn reversal, where this rule was misquoted against spec 1.1).
4. **Rename Identifiers With the Tool:** Run `work/rename-identifiers.py` for every identifier rename instead of hand-written search-and-replace scripts. The tool proves the old name is declared in the file, bounds each match by identifier characters, and checks the rewrite round-trips; ad-hoc scripts skip exactly those checks and leave half-renamed symbols behind. A rename also sweeps every reference in the repository, `docs/discussions/**` included: a superseded name left behind reads as a live anchor and rots the record.
