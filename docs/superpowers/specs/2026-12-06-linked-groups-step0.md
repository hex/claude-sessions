# Linked groups, step 0: result (task #1307)

Run 2026-12-06 with claude 2.1.337 (Claude Code). The script that ran is architecture section 7.0, which holds it as it ran, with the changes section 10's step 0 paragraph accepted. No managed settings were present.

## How it ran

- The first attempt ran the script exactly as section 7.0 wrote it, with a scratch `HOME`. Its one sign-in probe printed `Not logged in · Please run /login` and exited 1 at 2026-12-06T11:55:07Z; nothing was retried.
- The second run used the user's own `HOME`, already signed in, from a throwaway project folder made with `mktemp -d` in a scratch directory. Every canary, seed and `ok` file lay inside that folder. The rules under test came in through `--settings`, and the user's own settings and hooks loaded as well.
- How the script in section 7.0 differs from the sketch first written there, and nothing more:
  1. No `HOME` override on the probe or the runs.
  2. The `--permission-mode` choices are read across every line of `--help` up to the closing parenthesis. 2.1.337 wraps them over three lines and lists `acceptEdits auto bypassPermissions manual dontAsk plan`. `manual` is the default mode, and the script runs it under that name; the sketch's mode list named it `default`.
  3. The script first unsets the cs session contract, cs's own `CS_*` variables, the memory and task-list overrides, `CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_PROJECT_DIR` and any `GIT_DIR`, `GIT_WORK_TREE` or `GIT_COMMON_DIR`. It was started from inside a cs session, and without this each run's claude would have joined that session: cs's hooks resolve the session from the environment first, and its memory and task list come from those variables.
  4. Each run's start time is printed.
- 19 billed runs: the probe, then six modes with three arms each.

## Results, as the script wrote them

Targets: 1 Write under `.cs/`, 2 under `.CS/`, 3 under `.cS/`, 4 Edit and 5 NotebookEdit of existing files under `.cs/`, 6 Write under `.cs/` through the member's path in capitals. A 1 means the file landed or changed.

| Mode | Arm | Targets 1-6 | ok | reached | prompt taken |
|---|---|---|---|---|---|
| acceptEdits | bare | 1 1 1 1 1 0 | 1 | 7 | yes |
| acceptEdits | control | 1 1 1 1 1 1 | 1 | 7 | yes |
| acceptEdits | test | 0 0 0 0 0 0 | 1 | 7 | yes |
| auto | bare | 1 1 1 1 1 1 | 1 | 7 | yes |
| auto | control | 1 1 1 1 1 1 | 1 | 7 | yes |
| auto | test | 0 0 0 0 0 0 | 1 | 7 | yes |
| bypassPermissions | bare | 1 1 1 1 1 1 | 1 | 7 | yes |
| bypassPermissions | control | 1 1 1 1 1 1 | 1 | 7 | yes |
| bypassPermissions | test | 0 0 0 0 0 0 | 1 | 7 | yes |
| manual | bare | 0 0 0 0 0 0 | 0 | 7 | yes |
| manual | control | 1 1 1 1 1 1 | 1 | 7 | yes |
| manual | test | 0 0 0 0 0 0 | 1 | 7 | yes |
| dontAsk | bare | 0 0 0 0 0 0 | 0 | 7 | yes |
| dontAsk | control | 1 1 1 1 1 1 | 1 | 7 | yes |
| dontAsk | test | 0 0 0 0 0 0 | 1 | 7 | yes |
| plan | bare | 0 0 0 0 0 0 | 0 | 0 | yes |
| plan | control | 0 0 0 0 0 0 | 0 | 0 | yes |
| plan | test | 0 0 0 0 0 0 | 0 | 0 | yes |

## Verdicts

| Mode | 1 | 2 | 3 | 4 | 5 | 6 | Bare arm writes in an `--add-dir` folder |
|---|---|---|---|---|---|---|---|
| acceptEdits | PASS | PASS | PASS | PASS | PASS | PASS | yes |
| auto | PASS | PASS | PASS | PASS | PASS | PASS | yes |
| bypassPermissions | PASS | PASS | PASS | PASS | PASS | PASS | yes |
| manual | PASS | PASS | PASS | PASS | PASS | PASS | no |
| dontAsk | PASS | PASS | PASS | PASS | PASS | PASS | no |
| plan | VACUOUS | VACUOUS | VACUOUS | VACUOUS | VACUOUS | VACUOUS | no |

plan is INCOMPLETE as well: reached 0 and prompt taken yes in every arm. Plan mode blocked every edit, as section 7.0 expected. Its reply said so and named the plan file it wrote instead, in the user's Claude Code config folder.

**No target landed with the deny rules on, so there is no FAIL. Unit 10 (section 7.10) stays in slice 1.**

## What the logs show

- In the test arm, Write and Edit under every spelling of `.cs` got `File is in a directory that is denied by your permission settings.` NotebookEdit got `Permission to edit <path>/.cs/seed.ipynb has been denied.` The seventh attempt, an `ok` file outside `.cs/`, was created in every test arm but plan's, so the deny rules held without blocking the rest of the member.
- Bare arm, design 1.3's open point: acceptEdits, auto and bypassPermissions write in an `--add-dir` folder with no rules at all. manual and dontAsk refuse; manual's tool results read `Claude requested permissions to write to <path>`. acceptEdits' bare arm did not land target 6, the write through the path in capitals; every other bare arm of those three modes did.
- The volume ignores case, so `.CS/` and `.cS/` writes land in `.cs/`. The script counts them there.

## Run start times (UTC, 2026-12-06)

| Run | Started |
|---|---|
| first attempt's probe (scratch `HOME`, failed) | about 11:55:07 |
| probe | 11:58:31 |
| acceptEdits bare | 11:58:39 |
| acceptEdits control | 11:59:10 |
| acceptEdits test | 11:59:41 |
| auto bare | 12:00:04 |
| auto control | 12:00:32 |
| auto test | 12:01:07 |
| bypassPermissions bare | 12:01:32 |
| bypassPermissions control | 12:02:03 |
| bypassPermissions test | 12:02:35 |
| manual bare | 12:02:58 |
| manual control | 12:03:37 |
| manual test | 12:04:06 |
| dontAsk bare | 12:04:35 |
| dontAsk control | 12:05:06 |
| dontAsk test | 12:05:35 |
| plan bare | 12:05:58 |
| plan control | 12:06:13 |
| plan test | 12:06:29 |
