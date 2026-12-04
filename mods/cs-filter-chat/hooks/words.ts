// ABOUTME: cs-filter-chat's words: every string the engine shows for the mod, from the /filter-chat replies and log lines to the error lines that take a failed reply's place.
// ABOUTME: Pure. The error strings are the spec's (explore-features §6), pinned by tests.

export const labels = { you: '❯', mode: 'filter chat · /filter-chat to switch' } as const
export const marks = { dot: '·' } as const

// The lines filter chat hands the engine to draw on surfaces of the engine's
// own: its transcript notices (the engine leads each with `cs-filter-chat: `),
// the replies of /filter-chat and its slash menu row.
export const logs = {
  unread: (path: string, reason: string) => `could not read ${path}: ${reason}`,
  filterChatOff: (refusal: string) => `filter chat is off in this session: ${refusal}`,
  promptInkNotRead: (reason: string) => `CS_PROMPT_INK_DISABLE not read: ${reason}`,
  commandsNotListed: (reason: string) => `Claude Code's commands not listed again: ${reason}`,
} as const
export const replies = {
  notASession: 'this directory is not a cs session (no .cs/local), so nothing changed.',
  refused: (refusal: string) => `no filter chat change in this session: ${refusal}`,
  status: (on: boolean) => on ? 'on' : 'off',
  pinned: (on: boolean) => `CS_FILTER_CHAT in your environment wins, so filter chat stays ${on ? 'on' : 'off'} until you unset it there.`,
  switched: (on: boolean) => on ? "filter chat on: your messages and Claude's replies only" : "filter chat off: Claude Code's own drawing",
  usage: '/filter-chat toggles filter chat · /filter-chat on | off | status',
} as const
export const commands = {
  filterChat: { name: 'filter-chat', description: "Show only your messages and Claude's replies in this session: toggle, on, off or status", argumentHint: 'on | off | status', immediate: true },
} as const

/**
 * §3.1: a message that starts with a slash command: its name, then its
 * arguments (empty when it has none). The name must be one `commands` holds
 * (Claude Code's `$.command.list()` names as register.userCommands reads
 * them), spelled exactly, as Claude Code matches a typed name: a message that
 * starts with a slash word Claude Code lists no command for, such as a path
 * (`/tmp is full of logs`), another case of a listed name, or an alias, is
 * no command.
 */
export function slashCommand(text: string, commands: ReadonlySet<string>): { readonly name: string; readonly args: string } | undefined {
  const match = /^(\/[A-Za-z0-9][\w:.-]*)(?:\s+([\s\S]*))?$/.exec(text.trim())
  if (!match?.[1] || !commands.has(match[1].slice(1))) return undefined
  return { name: match[1], args: (match[2] ?? '').trim() }
}

export type Tone = 'violet' | 'red' | 'plain'
export type ErrorLine = { readonly head: string; readonly rest: readonly string[]; readonly tone: Tone; readonly act: boolean }

/**
 * §6 rules 1-12, first match wins. Ruling §20.6: rules 1 and 2 (safeguards)
 * need an error prefix or a whole one-line reply; multiline quoted prose stays a reply.
 */
export function errorLine(text: string): ErrorLine | undefined {
  const prefixed = /^(?:API Error|Error:|Request timed out|Connection error|Claude AI usage limit|Credit balance|Invalid API key|Please run \/login|Prompt is too long)/i.test(text)
  if (!prefixed && text.includes('\n')) return undefined
  const content = text.replace(/^(?:API Error|Error):?\s*/i, '')
  const who = content.match(/^(.{1,40})['’]s safeguards/i)?.[1]
  const line = (head: string, rest: readonly string[], tone: Tone, act = tone === 'red'): ErrorLine => ({ head, rest, tone, act })
  if (who && /stopped the response above|continuing/i.test(content)) return line(`${who}'s safeguards cut the reply above`, ['Claude continues', 'esc esc goes back to an earlier message'], 'violet')
  if (/stopped by a safety classifier/i.test(content)) return line('A safeguard cut the reply above', ['Claude continues', 'esc esc goes back to an earlier message'], 'violet')
  if (!prefixed) return undefined
  if (/safeguards|usage policy|\/legal\/aup/i.test(content)) return line(`${who ?? 'The model'}'s safeguards stopped this reply`, ['often a false alarm', 'esc esc to edit your message, or /model to switch'], 'violet', true)
  if (/529|overloaded/i.test(content)) return line("Claude's servers are busy", ['not your setup', 'Claude Code retries, or send again'], 'plain')
  if (/usage limit|rate limit|429/i.test(content)) {
    const reset = content.match(/resets?\s+([^\n,;]+)/i)?.[1]?.trim()
    return line('Usage limit reached', [...(reset ? [`resets ${reset}`] : []), 'nothing is lost', '/model to switch'], 'red')
  }
  if (/prompt is too long|context length|too many tokens/i.test(content)) return line('This chat is too long for the model', ['run /compact', 'nothing is lost'], 'red')
  if (/401|403|authentication|login|api key|oauth/i.test(content)) return line('Login needed', ['run /login', 'nothing is lost'], 'red')
  if (/credit|billing/i.test(content)) return line('Billing problem on the account', ['nothing is lost'], 'red')
  if (/connection|network|socket|timeout|timed out/i.test(content)) return line('Connection lost', ['check your internet', 'send again to retry'], 'plain')
  if (/\b5\d\d\b|server_error|internal/i.test(content)) return line("Server error on Claude's side", ['your work is kept', 'send a message to try again'], 'plain')
  if (/400|invalid_request|max_output/i.test(content)) return line('Claude refused this request', ['ctrl+o shows why', 'esc esc to edit your message'], 'red')
  return line('Claude Code hit an error', ['ctrl+o shows it'], 'plain')
}
