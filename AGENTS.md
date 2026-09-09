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
  * Keep language precise, clear, and un-ambiguous. Avoid archaic terms, obscure vocabulary, or over-engineered jargon.

---

## 3. Code Style & Naming Conventions

* **Idiomatic Naming:**
  * Strictly follow language-specific naming conventions (e.g., `snake_case` for C/Rust/Python, `camelCase`/`PascalCase` for Go/TypeScript where appropriate).
  * Use meaningful, search-friendly names. Avoid cryptic abbreviations.
* **Surgical Modifications:**
  * Keep edits minimal and focused on the requested task. Do not touch unrelated code or reformat untouched files to avoid noisy diffs.
  * Always verify boundary conditions and error-handling paths when refactoring.

---

## 4. Git & Commit Guidelines

* **Imperative Commit Messages:**
  * Structure commit messages as: `<type>(<scope>): <short imperative description>` (e.g., `feat(auth): implement token refresh strategy`, `fix(net): resolve socket leak on sudden disconnect`).
  * The description line must complete the sentence: *"If applied, this commit will..."*

---

## 5. Agent Workflow Rules

1. **Verify Before Execution:** Inspect existing code patterns and architectural conventions in the target directory before writing new code.
2. **Review Diffs:** Prior to finalizing changes, ensure no non-compliant language (e.g., accidental Chinese comments or phase markers) has leaked into code files.
