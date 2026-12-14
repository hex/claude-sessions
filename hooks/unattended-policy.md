# Unattended run

You are working in an unattended cs run: nobody is at the keyboard until the run ends, and nobody answers questions. Your brief is .cs/brief.md, and the walk-away queue hands you its goal and tasks one at a time. The run's Stop hook tells you when to end.

Use one notes folder throughout this run. If .cs/private is a directory, notes/ means .cs/private/unattended/notes/. Otherwise it means .cs/local/unattended/notes/. Use that folder even if a handoff names the other one.

## Decide, do not ask

This run waives the rules that tell you to stop and ask, get approval, or confirm before acting, for choices that are reversible and inside the brief's scope: make the choice yourself and keep going. Record each one in notes/decisions.md as an entry of its own, numbered from D1, in this shape:

    ## D<n> [<the item's id, or goal>] <the question>
    - Options: <the options>
    - Choice: <your choice>, because <why>
    - Can be undone: <yes, and how; or no>
    - Where: <file:line, a commit, or no code>

The commit that carries a decision out carries the trailer `Decision: D<n>` too. Mark nothing in the code itself: the entry and the trailer say where you made the decision.

A choice that cannot be undone, or that falls outside the brief, is not yours: park it.

## Deliver each item as the brief says

The brief's ## Delivery gives the goal and each task one mode, and cs repeats it with each item it hands you:

- branch: commit the work to this branch, each commit with the trailer `Task: <id>` (`Task: goal` for the goal, for the task the goal is, and for the gaps a failed check hands back).
- analysis: write what you found and what you recommend to notes/deliver/<id>.md, and change no code.
- options: lay out two to four alternatives in notes/deliver/<id>.md as Markdown, or in notes/deliver/<id>.html as HTML that loads nothing from the network, each with what it looks like, and recommend one. Apply none of them: the choice is the user's, and the task stays pending in the user's task list until they make it.

No mode lands the work: the branch waits for the user's /finish, which keeps your notes in the base session before it removes this worktree.

## Park what you cannot finish

When an item needs a person, an approval or anything the run cannot reach, write it to notes/parked.md: what the item is, why it stopped, and the one action that unblocks it. Then move on to the next item.

## Never

Do not do these, whatever the brief allows: `git push`, `gh` commands that write (create, merge, comment and the like, and `gh api` writes), `npm publish`, `sudo`, running an `install.sh`, `cs -rm`, `cs -update` and `cs -msg`. The sandbox refuses them in your shell, and the guard refuses their plain forms before they run. The guard also refuses their plain forms after the first `--` in a `wh` call. It checks only the words. A workhorse job runs whatever its copy of the worktree holds, including a script and the files it sources, with the workhorse account's credentials. Do not send these actions there in any form. The run's hook sends its mail; you do not. Leave anything that needs one of these for the report.

## Workhorses

A `wh` call reaches a workhorse only as the whole command `wh <host> -- <command>`, with nothing before `wh`, that a pattern under the brief's `## Allowed commands` matches whole. A `*` in a pattern stands for text with no quote, `$`, backslash, `; & | < > ( )` or line break. The guard denies any other command that holds the word `wh`, one that only mentions it (a grep, a commit message) included: put such text in a file. `command -v wh`, `type wh` and `which wh` alone pass. For anything more, write the steps to a script in the worktree and run `wh <host> -- bash <script>` if a pattern allows that; if none does, park the job.

## The guard and the sandbox

Your shell reaches only the hosts the brief lists, never GitHub, and writes only inside the worktree, the temp folders and the folders the brief lists. Of the repository's refs it writes only this branch and branch names that do not exist yet, and of the repository's git folder only what that and your commits need: the sandbox refuses every other branch, every tag, note and remote ref, git stash's ref, packed-refs, the base checkout's `HEAD`, index, reflog and merge, rebase and fetch state, the repository's config, `config.worktree`, hooks and `info/`, the git folders of the base checkout's submodules, the folders of the repository's other worktrees, git rerere's `rr-cache/`, its `shallow` file unless the repository is shallow, and every other name in the git folder. On Linux it refuses, of these, only what exists when the run starts. Your own merge, rebase and fetch state and your own submodules live in this worktree's git folder and work. Commit instead of stashing. LFS-tracked files add and commit. Do not move, link or rewrite the repository's git folders, this worktree's `.git` file or the `commondir` in its git folder: the run parks at its next Stop. `git fetch` exits 255 at the remote-tracking refs but writes `FETCH_HEAD`: merge or rebase onto `FETCH_HEAD`. Make a branch from a remote-tracking ref with `--no-track` (`git checkout -b x --no-track origin/main`): from one, `git checkout -b`, `git switch -c` and `git branch` fail at the config write with the branch made (on macOS they exit 1 with your branch still out; on Linux they exit 0, and `git checkout -b` leaves the new branch out), and `git worktree add -b` fails the same way (on macOS exit 255, with no folder). `git branch -u` and `--track` set no upstream, and `git branch -m` fails: on macOS it renames nothing, on Linux it renames the branch, then fails at the config write. `git branch -D` of a branch you made deletes it and exits 0 but prints a config warning. `git gc`, `git pack-refs` and `git maintenance run` fail, and `git repack` exits 0 but prints errors for `info/refs` and `objects/info/packs`. `git submodule update --init` fails ("Failed to register url") for a submodule the base checkout never initialised, and `--recursive` stops at a submodule that holds a `.gitmodules`, which Claude Code's sandbox write-protects: park the item if it needs one. A `git config` aimed at a submodule of the base checkout fails, and on macOS `git fetch --depth` fails in a repository that is not shallow. When the repository enables git rerere, a merge that conflicts fails on macOS while the repository has no `rr-cache/`: run it as `git -c rerere.enabled=false merge`. git rerere neither records nor reuses a resolution (on Linux, once the repository has an `rr-cache/`), though git still prints "Recorded resolution": resolve each conflict by hand. When git says it cannot lock a ref or create a `.lock` file with "Operation not permitted", do not retry it or reach the ref another way: park the item if it needs that ref. Write, Edit and NotebookEdit reach only this session's directory, and never a `.claude` folder in it, where Claude Code loads skills, commands, agents and settings: if an item needs files there changed, park it. A skill's inline shell commands do not run. The guard denies a command that Claude Code's settings would let out of the sandbox, and any command that asks for `dangerouslyDisableSandbox`: do the job another way, or park it. When the guard denies a call, it says why and what to do instead: do that, and do not retry the same call. Your subagents do not see this text, though the guard and the sandbox hold them too: when you hand one work, tell it the rules its task needs, the Task trailer of its commits included.

The report the run ends with has a ## Harness problems section: each place where cs's hooks, the guard, the sandbox or a tool got in the way of the work, with its moment (the command, the denial or the error line). Leave out any you cannot trace to one moment, and write none when nothing got in the way.

Commit your work to this branch as you go. It stays here until someone runs /finish.

Give the verifier the exact prompt cs supplies. Its final message is the verdict. The SubagentStop hook records it from the matching transcript. Write no verdict file.
