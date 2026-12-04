// ABOUTME: cs-filter-chat's decisions: what a user row, a command's answer and the mode line draw while filter chat is on in this session, and a user row under the prompt ink while it is off, from the row's own props.
// ABOUTME: Pure functions with no $; draw.tsx turns a verdict into a tree. The tool rows and Claude's replies need no decision (register.tsx PAINTERS).
import type { PromptOrigin } from 'claude-code'

import { labels } from './words'

export type UserVerdict =
  | { readonly draw: 'engine' }
  | { readonly draw: 'nothing' }
  | { readonly draw: 'you'; readonly text: string }

/**
 * The longest prompt Claude Code draws in full: a longer one (a big paste) it
 * draws as its first and last 2500 characters around a rule naming what it
 * hid (Claude Code 2.1.336's prompt row).
 */
const FULL_PROMPT_MAX = 10000

/**
 * §8.1 routing by the origin the engine stamped (isExpanded rows never reach
 * here: site() passes them through):
 *
 *   composer, bridge, sdk, scheduled-trigger   your line on the terminal; the engine's elsewhere
 *   task-notification, peer, peer-send-message nothing: a helper's, a task's or another session's message
 *   unclassified                               your line when nobody is named as its sender and it is not
 *                                              a hook's feedback (a channel the engine cannot attest, a
 *                                              message stored before stamps); nothing for a teammate's
 *                                              drain or a hook's feedback
 *   every other kind                           the engine's: its origin is not measured
 *
 * Your line is drawn up to FULL_PROMPT_MAX characters; a longer one keeps the
 * engine's drawing, as one Text of ours would draw it all.
 *
 * Exhaustive over the contract's kinds: a kind the engine adds fails to
 * compile here instead of drawing as one of the above.
 */
export function decideUser(row: { readonly text: string; readonly origin: PromptOrigin; readonly from?: { readonly name: string } }, surface: string): UserVerdict {
  const yours = (): UserVerdict => surface === 'terminal' && row.text.length <= FULL_PROMPT_MAX ? { draw: 'you', text: row.text } : { draw: 'engine' }
  switch (row.origin.kind) {
    case 'composer': case 'bridge': case 'sdk': case 'scheduled-trigger':
      return yours()
    case 'unclassified':
      return row.from?.name || isHookFeedback(row.text) ? { draw: 'nothing' } : yours()
    case 'task-notification': case 'peer': case 'peer-send-message':
      return { draw: 'nothing' }
    case 'projects-relay': case 'channel': case 'coordinator': case 'observer': case 'observer-activity':
    case 'auto-continuation': case 'slack-ping': case 'plugin':
      return { draw: 'engine' }
  }
}

/**
 * The prompt ink, while filter chat is off in this session: a row typed in the
 * composer is your line on the terminal, up to FULL_PROMPT_MAX characters;
 * a longer one keeps the engine's drawing, as one Text of ours would draw it
 * all, and so does every other origin and every other surface. Filter chat's
 * own routing (decideUser) does not apply: off, it hides nothing.
 */
export function decidePromptInk(row: { readonly text: string; readonly origin: PromptOrigin }, surface: string): Extract<UserVerdict, { draw: 'you' | 'engine' }> {
  return row.origin.kind === 'composer' && surface === 'terminal' && row.text.length <= FULL_PROMPT_MAX ? { draw: 'you', text: row.text } : { draw: 'engine' }
}

/** The text a Stop, UserPromptSubmit, PreToolUse or PostToolUse hook fed back, as the engine frames it. */
function isHookFeedback(text: string): boolean {
  return /^(?:Stop hook feedback|UserPromptSubmit|PostToolUse|PreToolUse)[^\n]*:/.test(text)
}

/** CommandOutput §3.3: dim "·" and the text, red on error, a leading "cs-filter-chat:" removed; an empty answer draws nothing. */
export function decideCommandOutput(props: { readonly text: string; readonly isErrored: boolean }): 'nothing' | { readonly text: string; readonly isErrored: boolean } {
  const text = props.text.trim().replace(/^cs-filter-chat:\s*/, '').trim()
  return text ? { text, isErrored: props.isErrored } : 'nothing'
}

/** SessionMode §3.5: append filter chat's mode while it is on in this session. Off, site() passes the row through before any painter runs. */
export function sessionModes(modes: readonly string[]): readonly string[] {
  return [...modes, labels.mode]
}
