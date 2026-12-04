<!--
Keep the shown text short. Put long output in the collapsed <details> blocks.
Delete a section or a block that does not apply.
-->

## Summary

<!-- The problem a user or operator sees, in one or two sentences, with the numbers from before the change. Then what this PR changes, in one or two sentences. Start with "Fixes #<N>." when an issue exists, and do not repeat the issue. -->

## Cause

<!-- Bug fixes only. Two or three bullets with file:line links on main, pinned to a commit. -->

## Changes

<!-- About six bullets on behaviour. Do not describe the diff line by line. -->

## Verification

<!-- The new tests in one line, and which of them fail without the change. -->

<details>
<summary><code>make check</code></summary>

<!-- The result line of each step, from the last commit. -->

```
$ make check
```

</details>

<details>
<summary>Live run</summary>

<!-- The setup, the run before the change with its key log lines, then one line per step: what you did, then what you saw. -->

</details>

<details>
<summary>How to try it</summary>

<!-- 3 to 5 numbered steps with existing commands (make start, make dev-app, iex calls). Give the value to paste, the expected result, and what main does. -->

</details>

## Risk assessment

<!-- One line each. AGENTS.md refers to this list. Change the fields only here. -->

- Impact: <!-- What changes for users and operators when this ships. -->
- Blast radius: <!-- The modules and apps that change, and the ones that do not. -->
- Regression risk: <!-- Low, medium or high, with the reason. -->
- Rollback: <!-- How to revert: a commit revert, or the data and config steps. -->
- Hot upgrade of DeployEx: <!-- "safe" with the reason, or "full deployment" with the check that fails in "Deciding Whether the Next Version Supports Hot Upgrade" in AGENTS.md. For a fix in the hot upgrade path, say if the bug fires during the upgrade into this version. -->

## Notes

<!-- What an operator sees change, and the scope limits. Write "No linked issue." when there is none. -->
