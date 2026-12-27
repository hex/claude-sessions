---
name: session-history
description: Search this cs session's earlier conversations, the person's prompts and Claude's replies, including conversations whose transcripts Claude Code has since deleted. Invoke when a question needs a fact from an earlier conversation of this session (a decision, a number, a name, the reason for a change) that the memory files, narratives, handoffs, summary and git history do not hold, or when the user asks what an earlier conversation said or decided.
allowed-tools: Bash(~/.claude/skills/session-history/scripts/search.sh *)
---

Every conversation in this session leaves a transcript, and Claude Code
deletes transcripts after `cleanupPeriodDays`. cs keeps
a text index of each one beside the session: what the person typed and
Claude's replies, one line per message. It never holds tool calls or tool
output, nor what Claude Code put in the conversation as the user's (task
notifications, slash-command text, messages from other sessions, system
reminders). The index keeps a conversation's words after Claude Code deletes
its transcript.

## When

Check the session's own files first: `.cs/memory/`, the narratives and
`.cs/narrative-archive/`, `.cs/handoffs/`, `.cs/summary.md` and `git log`.
When the fact is not there, search the conversations. Lines under a
`## Past conversations` heading in a turn's context come from the same
index, added by cs's hooks; read one whole with `show` below.

## Search

Run the script as one plain command, with nothing piped into or out of it
and no variables:

```
~/.claude/skills/session-history/scripts/search.sh search '<regex>'
```

The regex is ripgrep syntax and ignores case; add `--case-sensitive` before
it to match case. The search leaves out the conversation you are in, whose
own words would answer it; add `--include-current` to search it too. Each
hit is one line:

```
<conversation id> <timestamp> user|assistant: <text around the match>
```

Hits come newest conversation first, at most 40, each showing up to 300
characters either side of the match, with `...` where the message goes on.
A line on stderr says how many more matched; narrow the regex then. Another line
on stderr says when another run was bringing the index up to date: the hits
may then miss that run's newest lines. In a macOS group session and in a
fenced job the sandbox denies writes to the index, so a search reads it as
the last turn left it, and a line on stderr says how many conversations have
newer lines. cs adds them when a turn ends. Search
for the distinctive words the answer would contain (a file name, a flag, a
number, a term), and try synonyms before concluding that no conversation said it.

## Read a hit in place

```
~/.claude/skills/session-history/scripts/search.sh show <conversation id> <timestamp> [lines]
```

prints that message whole, marked with `>`, and the `lines` messages either
side (5 by default), from the index.

## Reporting

Quote what the conversation said and name its conversation id and date. A
conversation records what someone said at the time; when the files or git say
otherwise now, say so rather than repeating the old answer as current.
