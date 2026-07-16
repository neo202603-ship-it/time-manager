# Superpowers Compound Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install Compound Engineering natively and automatically capture reusable lessons after a successful Superpowers final review.

**Architecture:** Codex's native marketplace owns plugin installation and updates. A single delimited block in `/Users/neo/.codex/AGENTS.md` connects the Superpowers final-review gate to `ce-compound mode:headless` without editing vendor-managed plugin caches.

**Tech Stack:** Codex CLI plugin manager, Markdown global instructions, Git for the repository-local design and plan artifacts.

## Global Constraints

- Preserve every byte of `/Users/neo/.codex/AGENTS.md` outside the integration-owned block.
- Invoke `ce-compound` only after the final review passes and all Critical and Important findings are resolved and re-verified.
- Capture only non-trivial, reusable learnings in repositories that accept `docs/solutions/` as tracked knowledge.
- Use `mode:headless`; the Compound step must not edit repository `AGENTS.md` or `CLAUDE.md` files.
- Do not copy a single Compound skill or patch the cached Superpowers plugin.
- Do not apply the global integration block unless the Compound plugin is installed and enabled.

---

### Task 1: Install the Native Compound Engineering Plugin

**Files:**
- Modify externally through Codex CLI: `/Users/neo/.codex/config.toml` and Codex-managed plugin marketplace/cache state
- Verify: Codex marketplace and plugin listings

**Interfaces:**
- Consumes: GitHub marketplace source `EveryInc/compound-engineering-plugin` at ref `main`
- Produces: Installed selector `compound-engineering@compound-engineering-plugin` with the `ce-compound` skill and bundled resources

- [ ] **Step 1: Verify the marketplace is absent before installation**

Run:

```bash
codex plugin marketplace list
```

Expected: exit 0 and no row named `compound-engineering-plugin`.

- [ ] **Step 2: Register the marketplace**

Run with network and global-config approval:

```bash
codex plugin marketplace add EveryInc/compound-engineering-plugin --ref main --json
```

Expected: exit 0 and JSON identifying the configured `compound-engineering-plugin` marketplace.

- [ ] **Step 3: Install the plugin from the registered marketplace**

Run with global-config approval:

```bash
codex plugin add compound-engineering@compound-engineering-plugin --json
```

Expected: exit 0 and JSON reporting `compound-engineering` as installed and enabled.

- [ ] **Step 4: Verify marketplace and plugin state**

Run:

```bash
codex plugin marketplace list
codex plugin list
```

Expected: `compound-engineering-plugin` appears in the marketplace list, and `compound-engineering@compound-engineering-plugin` appears as `installed, enabled`.

- [ ] **Step 5: Verify the installed skill payload**

Use the `installedPath` returned by the successful install command, then run:

```bash
PLUGIN_PATH=/Users/neo/.codex/plugins/cache/compound-engineering-plugin/compound-engineering/3.19.0
test -f "$PLUGIN_PATH/skills/ce-compound/SKILL.md"
test -f "$PLUGIN_PATH/skills/ce-compound/scripts/validate-frontmatter.py"
test -f "$PLUGIN_PATH/skills/ce-compound/scripts/validate-doc-claims.py"
rg -n '^name: ce-compound$|mode:headless|docs/solutions' "$PLUGIN_PATH/skills/ce-compound/SKILL.md"
```

Expected: matches confirm the `ce-compound` skill, headless mode, and `docs/solutions/` output contract are present.

### Task 2: Add the Superpowers-to-Compound Closing Rule

**Files:**
- Modify: `/Users/neo/.codex/AGENTS.md`
- Test: exact sentinel count and preservation comparison outside the owned block

**Interfaces:**
- Consumes: Installed `ce-compound` skill from Task 1 and the Superpowers final-review completion signal
- Produces: One global standing rule that orders final review, lesson capture, and branch finishing

- [ ] **Step 1: Capture the existing global instructions and prove the integration block is absent**

Run:

```bash
cp /Users/neo/.codex/AGENTS.md /tmp/codex-AGENTS.before-superpowers-compound.md
rg -n 'BEGIN SUPERPOWERS COMPOUND INTEGRATION|END SUPERPOWERS COMPOUND INTEGRATION' /Users/neo/.codex/AGENTS.md
```

Expected: `cp` exits 0; `rg` exits 1 with no matches.

- [ ] **Step 2: Add exactly one owned instruction block**

Use an approved global-file edit to append this exact block, leaving all existing bytes untouched before the new block:

```markdown
<!-- BEGIN SUPERPOWERS COMPOUND INTEGRATION -->
## Superpowers final-review knowledge capture

After a Superpowers final code review passes and every Critical and Important finding has been resolved and re-verified, evaluate the completed execution-review cycle before invoking `superpowers:finishing-a-development-branch`.

If the cycle produced a non-trivial, reusable learning and the repository accepts `docs/solutions/` as tracked knowledge, automatically invoke the `ce-compound` skill with `mode:headless`. Capture the verified symptoms or context, root cause or durable guidance, failed approaches, working solution, and prevention rules from the cycle. Continue to `superpowers:finishing-a-development-branch` only after the compound artifact is written and validated.

Skip knowledge capture for unverified work, trivial typos, purely mechanical changes, routine dependency bumps, or repositories that do not accept `docs/solutions/`. State the skip reason briefly in the final handoff. Headless compound runs must not edit repository `AGENTS.md` or `CLAUDE.md` files.
<!-- END SUPERPOWERS COMPOUND INTEGRATION -->
```

Run with global-file approval:

```bash
/usr/bin/python3 -c 'from pathlib import Path
p = Path("/Users/neo/.codex/AGENTS.md")
old = p.read_bytes()
assert b"BEGIN SUPERPOWERS COMPOUND INTEGRATION" not in old
block = """<!-- BEGIN SUPERPOWERS COMPOUND INTEGRATION -->
## Superpowers final-review knowledge capture

After a Superpowers final code review passes and every Critical and Important finding has been resolved and re-verified, evaluate the completed execution-review cycle before invoking `superpowers:finishing-a-development-branch`.

If the cycle produced a non-trivial, reusable learning and the repository accepts `docs/solutions/` as tracked knowledge, automatically invoke the `ce-compound` skill with `mode:headless`. Capture the verified symptoms or context, root cause or durable guidance, failed approaches, working solution, and prevention rules from the cycle. Continue to `superpowers:finishing-a-development-branch` only after the compound artifact is written and validated.

Skip knowledge capture for unverified work, trivial typos, purely mechanical changes, routine dependency bumps, or repositories that do not accept `docs/solutions/`. State the skip reason briefly in the final handoff. Headless compound runs must not edit repository `AGENTS.md` or `CLAUDE.md` files.
<!-- END SUPERPOWERS COMPOUND INTEGRATION -->"""
separator = b"" if not old or old.endswith(b"\n") else b"\n"
p.write_bytes(old + separator + block.encode("utf-8") + b"\n")'
```

Expected: exit 0 with no output.

- [ ] **Step 3: Verify the rule exists exactly once**

Run:

```bash
rg -c 'BEGIN SUPERPOWERS COMPOUND INTEGRATION' /Users/neo/.codex/AGENTS.md
rg -c 'END SUPERPOWERS COMPOUND INTEGRATION' /Users/neo/.codex/AGENTS.md
rg -n 'final code review passes|mode:headless|finishing-a-development-branch|docs/solutions' /Users/neo/.codex/AGENTS.md
```

Expected: both sentinel counts are `1`; the contract search matches the review gate, headless mode, branch-finishing order, and knowledge-store condition.

- [ ] **Step 4: Verify unrelated instructions were preserved**

Verify that the updated file begins with the exact bytes captured before the append.

Run:

```bash
/usr/bin/python3 -c 'from pathlib import Path; before = Path("/tmp/codex-AGENTS.before-superpowers-compound.md").read_bytes(); after = Path("/Users/neo/.codex/AGENTS.md").read_bytes(); assert after.startswith(before), "existing global instructions changed"'
```

Expected: exit 0 with no output.

### Task 3: Final Verification and Handoff

**Files:**
- Verify: `/Users/neo/.codex/AGENTS.md`
- Verify: Codex-managed Compound Engineering plugin directory
- Modify: none

**Interfaces:**
- Consumes: Completed native install and global integration rule
- Produces: Evidence that the next Codex session can discover and apply the integrated closing loop

- [ ] **Step 1: Run the complete static verification suite**

Run:

```bash
codex plugin marketplace list
codex plugin list
rg -c 'BEGIN SUPERPOWERS COMPOUND INTEGRATION' /Users/neo/.codex/AGENTS.md
rg -c 'END SUPERPOWERS COMPOUND INTEGRATION' /Users/neo/.codex/AGENTS.md
```

Expected: the marketplace and installed plugin are visible and both sentinel counts are `1`.

- [ ] **Step 2: Check for obsolete legacy Compound instructions**

Run:

```bash
rg -n 'BEGIN COMPOUND CODEX TOOL MAP|END COMPOUND CODEX TOOL MAP' /Users/neo/.codex/AGENTS.md
```

Expected: exit 1 with no obsolete legacy tool-map block.

- [ ] **Step 3: Report the activation boundary**

Report that installation and static integration are complete, and that Codex must be restarted before the newly installed `ce-compound` skill is available to new conversations.
