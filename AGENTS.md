# Agent Directives & Engineering Guidelines

This repository enforces strict engineering standards aligned with top-tier open-source projects. All AI agents, automated tools, and contributors must strictly adhere to the following directives when operating within this codebase.

---

## 1. Language & Communication Protocols

* **Codebase Language (Strictly English Only):**
  * All source code, identifiers, inline comments, docstrings, system logs, commit messages, PR descriptions, and branch names MUST be written entirely in clear, natural, and technical English.
  * No Chinese characters, unicode text, or non-English terminology are allowed anywhere within source code files.
* **Bilingual Boundary (Chinese Scope):**
  * Chinese is reserved EXCLUSIVELY for:
    1. Direct conversational interactions with the user in the agent chat interface.
    2. Explicitly designated Chinese documentation files (e.g., `README_ZH.md` or files inside localized doc directories).

---

## 2. Code Commenting Standards

* **Focus on Context, Intent, and Rationale ("Why", Not "What"):**
  * Do NOT write redundant comments that merely restate self-explanatory code (e.g., avoid `i++; // increment i`). This creates visual noise.
  * Comments must clarify **WHY** a particular solution was chosen, document **complex algorithmic logic**, explain **non-obvious workarounds**, or provide crucial **architectural context**.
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
  * NEVER use bare letter-number tags (`G6`, `item 18`, `L2b`, `B1`, `V75`, `R3`) or phase/stage labels in code, comments, docs, filenames, commit messages, branch names, or conversation.
  * Name the thing instead: symptom + mechanism + case filename (e.g., `cancel rollback skipping user defer`). Cross-references use section names in parentheses after the real name, never a bare number.
  * Exception: `docs/review-zlower.md` uses stable `D<n>`/`U<n>` anchors because that ledger predates this rule; the anchor is an index, not the name. New findings still state symptom + mechanism first, and references write the name followed by the anchor.
  * Dated snapshots (`docs/sessions/**`, `docs/archive/**`) are frozen history and exempt.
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
  * The sole sanctioned exception is a contract-based recovery, where the value's membership in a mutable outer object is a documented precondition of the API that performs the cast -- the way C's `container_of` does. Such a cast lives in exactly one place, carries its precondition in the doc comment, and states what makes the value mutable (`Task.fromCtx` is the reference case: the argument must be a live task's `ctx` field, and `@spawn` allocated that head). Anywhere else, the answer is a `*const` parameter and a `*const` result.
  * Prefer `@alignCast(@fieldParentPtr(...))` over `@alignCast(@ptrCast(...))`: the field's offset is comptime-known and may be nonzero, so a `@ptrCast` produces a pointer into the wrong bytes while still compiling.

---

## 5. Git & Commit Guidelines

* **Imperative Commit Messages:**
  * Structure commit messages as: `<type>(<scope>): <short imperative description>` (e.g., `feat(auth): implement token refresh strategy`, `fix(net): resolve socket leak on sudden disconnect`).
  * The description line must complete the sentence: *"If applied, this commit will..."*

---

## 6. Agent Workflow Rules

1. **Verify Before Execution:** Inspect existing code patterns and architectural conventions in the target directory before writing new code. Take the time to understand how the code actually works and why it is shaped that way; an edit made before the logic is clear looks plausible while breaking something the reading would have caught. Rushing is the failure mode this rule exists to prevent.
2. **Review Diffs:** Run `git diff` after editing and read every hunk before finalizing, checking that no forbidden abbreviations, non-compliant language (e.g., accidental Chinese comments), phase markers, or opaque process codenames (see Naming Conventions) have leaked into code files, and that nothing beyond the requested task moved. A diff nobody read is a change nobody reviewed.
3. **Tests Are Specification:** A legitimate test that fails indicts the product, never the test. Do NOT rewrite test expectations to match current implementation behavior; doing so destroys evidence. When implementation and test disagree, suspect implementation first. Changing what a test pins requires either a user-confirmed product decision or an articulated reason the test itself is stale (e.g., a superseded spec cited with in-code references and blessed counter-cases), presented to the user before editing. Precedence is explicit: the spec document (`docs/zpass-final.md`) outranks pinned tests, which outrank the implementation. When the spec mandates a behavior (e.g. a compile error), a test pinning anything else is stale by definition - never "fix" the product to satisfy it (lesson from the empty-z_fn reversal, where this rule was misquoted against spec 1.1).
4. **Rename Identifiers With the Tool:** Run `work/tools/rename-identifiers.py` for every identifier rename instead of hand-written search-and-replace scripts. The tool proves the old name is declared in the file, bounds each match by identifier characters, and checks the rewrite round-trips; ad-hoc scripts skip exactly those checks and leave half-renamed symbols behind. A rename also sweeps every reference in the repository, historical documents included: a superseded name left behind reads as a live anchor and rots the record.
