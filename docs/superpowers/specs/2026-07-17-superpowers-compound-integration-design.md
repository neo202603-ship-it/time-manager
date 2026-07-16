# Superpowers Compound Integration Design

## Goal

Install EveryInc's Compound Engineering plugin through Codex's native plugin system and make `ce-compound` the closing knowledge-capture step after a successful Superpowers final review.

## Scope

- Register `EveryInc/compound-engineering-plugin` as a Codex marketplace.
- Install and enable the `compound-engineering` plugin from that marketplace.
- Add a narrowly scoped standing rule to the global Codex instruction file.
- Preserve all unrelated content already present in the global instruction file.
- Verify both the native plugin registration and the installed rule.

## Workflow Integration

The integrated completion flow is:

1. Complete implementation and normal verification.
2. Run the Superpowers final code review.
3. Resolve all Critical and Important review findings and re-verify the result.
4. If the cycle produced a non-trivial, reusable learning and the repository accepts `docs/solutions/` as tracked knowledge, invoke the `ce-compound` skill with `mode:headless`.
5. Continue to `superpowers:finishing-a-development-branch` for merge, PR, keep, or discard handling.

`ce-compound` remains conditional. Trivial typos, mechanical formatting, routine dependency bumps, unverified fixes, and repositories that do not accept `docs/solutions/` do not create a learning document.

## Persistence Strategy

Use the native Codex marketplace and plugin commands so Compound Engineering can be listed, upgraded, and removed through Codex. Do not copy an individual skill out of the repository and do not patch the cached Superpowers plugin, because those approaches can omit bundled assets or be overwritten by updates.

Store the integration rule in `~/.codex/AGENTS.md` inside a clearly delimited block owned by this integration. If an equivalent block already exists, update it in place instead of duplicating it.

## Safety and Error Handling

- Inspect the global instruction file before editing it.
- Never replace or reorder unrelated user instructions.
- Use the headless Compound mode so the final-review handoff is not interrupted by discoverability prompts.
- Headless mode may write `docs/solutions/` and `CONCEPTS.md`, but must not edit repository instruction files automatically.
- If marketplace registration or plugin installation fails, preserve the exact error and leave the global integration rule unapplied until the plugin is available.
- If plugin installation succeeds but rule application fails, report the partial state explicitly.

## Verification

Completion requires all of the following:

- `codex plugin marketplace list` shows the Compound Engineering marketplace.
- `codex plugin list` shows `compound-engineering` as installed and enabled.
- The installed plugin contains the `ce-compound` skill and its bundled resources.
- The global instruction file contains exactly one integration block with the review-to-compound ordering and conditional eligibility rules.
- Existing global instructions remain byte-for-byte unchanged outside the owned block.

Codex must be restarted after installation so the new plugin skills are discoverable in subsequent turns.

## Non-goals

- Replacing Superpowers planning, implementation, review, or branch-finishing skills.
- Running the full Compound Engineering feature workflow for every task.
- Capturing trivial or repository-inappropriate learnings.
- Editing vendor-managed Superpowers cache files.
