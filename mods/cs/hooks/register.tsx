/* @jsxRuntime classic */
/* @jsx h */
/* @jsxFrag Fragment */
// ABOUTME: cs mod: keys under the prompt, at the right of the permission notice: rotate at the rotate mark, wrap up, filter chat, and /clear with its countdown once a handoff is armed.
// ABOUTME: Above the prompt a band: the key that starts a queue nothing runs, mail, the features word and the /finish gate, and the keys themselves where the footer has no safe place for them.
// ABOUTME: A turn ending at the forced mark (80% fallback) runs /rotate itself, then counts down to the /clear (session colour, amber, crit); session.start writes a heartbeat for doctor.
// ABOUTME: /queue adds a task to the session's walk-away queue through `cs -queue add`, at once even mid-turn; bare, it prints `cs -queue list`. /finish toasts its start and outcome and, while its gate runs, the band carries the elapsed time.
// ABOUTME: The band carries a rail: one tick per prompt on the transcript's live branch (read after each turn), the one being read thick; a press or /cs next|prev|first|last|N scrolls the transcript to that prompt, and after `/cs ` the typeahead lists those words and the prompts a typed word matches; bare /cs goes on to the cs panel.
import type { On, EngineInterface, RenderElement, RenderSurface } from 'claude-code'

import { fileSettingsFrom, fileValueOf } from './cs-config'
import type { FileSetting } from './cs-config'

declare const h: any
declare const Fragment: any

// Without matching marks, the rotate key follows the gauge's amber fallback.
export const DEFAULT_PERCENT = 40

// The count's colour ramp, in the status bar's inks. KEEP IN SYNC with _sgr in
// bin/cs-statusline (tests/test_mod_rotate.sh pins every value here against
// it): the session palette is Claude Code's /color, the tab colour cs sets;
// amber and crit are the bar's warning and critical inks. Amber pivots on the
// measured background's luminance and falls back to the theme; crit follows
// the theme.
export const SESSION_PALETTE: Record<string, string> = {
  red: '220,38,38', blue: '106,155,204', green: '22,163,74', yellow: '202,138,4',
  purple: '130,125,189', orange: '217,119,87', pink: '196,102,134', cyan: '8,145,178',
}
export const AMBER_LIGHT = '180,83,9'
export const AMBER_DARK = '251,191,36'
export const CRIT_LIGHT = '215,0,21'
export const CRIT_DARK = '255,69,58'
// Seconds left at which the count turns amber, and then crit (below CRIT_AT).
export const AMBER_AT = 10
export const CRIT_AT = 5

// The colour the count wears with `left` seconds to go: the session's own
// colour while there is time (none, so the surrounding ink, when the session
// has no colour in the palette), amber from AMBER_AT, crit under CRIT_AT.
export function countdownColor(left: number, session: string | undefined, bg: string | undefined, theme: string | undefined): string | undefined {
  if (left < CRIT_AT) return `rgb(${theme === 'dark' ? CRIT_DARK : CRIT_LIGHT})`
  if (left <= AMBER_AT) return amberColor(bg, theme)
  return paletteColor(session)
}

// The bar's amber for this terminal: pivoted on the measured background's
// luminance, and on the theme when there is no measurement.
export function amberColor(bg: string | undefined, theme: string | undefined): string {
  const rgb = (bg ?? '').split(';').map(part => (/^\s*\d{1,3}\s*$/.test(part) ? Number(part) : NaN))
  const measured = rgb.length === 3 && rgb.every(v => v <= 255)
  const light = measured ? 2126 * rgb[0] + 7152 * rgb[1] + 722 * rgb[2] >= 1530000 : theme !== 'dark'
  return `rgb(${light ? AMBER_LIGHT : AMBER_DARK})`
}

// A session colour name as an rgb() the engine paints, or undefined for a name
// outside the palette (state hand-edited, or from a newer Claude Code).
export function paletteColor(name: string | undefined): string | undefined {
  const rgb = name === undefined ? undefined : SESSION_PALETTE[name]
  return rgb === undefined ? undefined : `rgb(${rgb})`
}

// Doctor observes the mod RUNNING, not merely installed: under a managed
// machine's policy a mod can load and never run. Written when the plugin loads
// (process start or reload; session.start does not fire on /clear). Path is
// relative to the session's folder.
export const HEARTBEAT = '.cs/local/cs.heartbeat'
// Written by /wrap's last pass: the conversation it wrapped.
export const WRAPPED = '.cs/local/wrapped'

// The rotate skill's last step writes the handoff's basename here; cs's
// SessionStart hook reads it on the next conversation and starts the handoff's
// next step. While it names a handoff the conversation has nothing left to do
// but /clear, whatever the context reads. An encrypted session keeps the
// marker and its handoffs behind .cs/private (a link into its vault).
export const MARKER = '.cs/local/pending-handoff'
export const HANDOFFS = '.cs/handoffs'
export const PRIVATE_MARKER = '.cs/private/pending-handoff'
export const PRIVATE_HANDOFFS = '.cs/private/handoffs'

// The conversation a forced rotation already ran /rotate for, by id. Written
// BEFORE the run is scheduled: a rotation that fails must not be retried at
// the end of every turn. Module state would not do: it survives a /clear
// (measured; a timer started before one kept firing after it) and is lost
// on a reload of the mod.
export const FORCED = '.cs/local/cs.forced'
// The conversation whose rotate button was pressed, by id, from just before
// the press runs /rotate until the end of the next main-loop turn: cs
// -archive-tasks plan reads it, as it reads FORCED, so the one-key rotation
// does not stop to ask. Emptied at that turn's end, so a /rotate typed later
// in the conversation asks as a manual one does.
export const PRESSED = '.cs/local/cs.pressed'

// Once the forced rotation has armed its handoff, how long the band counts
// down before the mod runs the /clear itself. Pressing the button or sending a
// prompt stops it.
export const GRACE_SECONDS = 20
// Without matching marks, force at the queue drain's fallback percentage.
export const FORCE_DEFAULT = 80
// How long cs may take to say whether it trusts the session's control files
// (`cs -vet-session`, about 0.2 s measured) before the answer counts as a no.
const VET_TIMEOUT_MS = 10000
// How often an idle band asks cs for its features again, and how long one
// answer may take: the readiness walks git and the tree for every feature.
const FEATURES_POLL_MS = 30000
const FEATURES_TIMEOUT_MS = 20000
// How long cs may take to list its settings before the read counts as failed.
const SETTINGS_TIMEOUT_MS = 10000
// How long one append to the session log may take: each waits for the one
// before it, so one that hung would hold back every later line unsaid.
const RECORD_TIMEOUT_MS = 10000


// The wrap key's question, and the answer that runs /wrap. `$.ui.ask` opens
// the engine's own AskUserQuestion dialog and resolves to the label chosen, or
// to free text typed under Other, so the answer is compared exactly; it rejects
// when the dialog is dismissed and in a `-p` run, where there is nobody to ask.
export const WRAP_QUESTION = 'Run /wrap for this session?'
export const WRAP_YES = 'Yes, wrap up'

// Bare /queue's offer, and the prompt a Start sends when no turn is running.
// `cs -queue start` only arms the queue: the Stop hook hands over each task as
// a turn ends, so an idle session needs one turn to reach that first stop.
export const QUEUE_START = 'Start'
export const QUEUE_COMPACT = 'Compact'
// How much of a task a toast shows: a queued one, or the feature /finish lands.
const TOAST_TASK_CHARS = 60

function cutTask(task: string): string {
  return task.length > TOAST_TASK_CHARS ? `${task.slice(0, TOAST_TASK_CHARS)}…` : task
}

// /finish's progress, as cs records it while `cs <base> -integrate-feature`
// and `-retire-feature` run (_finish_progress_write in lib/30-worktree.sh):
// one record, replaced whole at each step, behind .cs/private in an encrypted
// session and in .cs/local otherwise. pid is the cs process that wrote it.
export const FINISH_RECORD = 'finish-progress.json'
// How often the watch /finish starts reads the record.
export const FINISH_POLL_MS = 1000
export type FinishRecord = {
  id: string
  pid: number
  task: string
  sha: string
  step: string
  gate_started?: number
  result?: string
  reason?: string
}
const FINISH_OUTCOMES = new Set(['landed', 'refused', 'retired'])

// Asked after Start or Compact: how the tasks run, as the word cs -queue start
// takes for each (none runs them in this conversation).
export const QUEUE_MODE_QUESTION = 'How should the queued tasks run?'
export const QUEUE_HERE = 'In this conversation'
export const QUEUE_SUBAGENTS = 'In subagents'
export const QUEUE_WORKFLOWS = 'As workflows'
const QUEUE_MODE_WORDS: Record<string, string[]> = { [QUEUE_HERE]: [], [QUEUE_SUBAGENTS]: ['subagents'], [QUEUE_WORKFLOWS]: ['workflow'] }
export const QUEUE_KICK = 'The cs walk-away queue is started. Reply with one short line saying so, then stop: the cs Stop hook hands you each queued task in turn.'

// Every line the mod hands the engine to draw on a surface of the engine's
// own: its dialogs, toasts, transcript notices, slash command replies and
// slash menu rows, one table per surface, so a design tool outside cs can draw
// each from these words. Claude Code leads each toast, notice and reply with the
// plugin's name, so no line names cs first; one that starts `cs <base>` or
// `cs -queue` names a cs command. An error arrives as the text its site makes
// of it: some keep the `Error: ` that String() gives, some only the message.
export type Ask = { question: string; header: string; options: string[] }
export const ASKS = {
  wrap: { question: WRAP_QUESTION, header: 'Wrap', options: [WRAP_YES, 'Not now'] },
  queueStart: (count: number): Ask => ({ question: `Start the ${count} queued ${count === 1 ? 'task' : 'tasks'} now?`, header: 'Queue', options: [QUEUE_START, 'Not yet', QUEUE_COMPACT] }),
  queueMode: { question: QUEUE_MODE_QUESTION, header: 'Queue', options: [QUEUE_HERE, QUEUE_SUBAGENTS, QUEUE_WORKFLOWS] },
} satisfies Record<string, Ask | ((...args: never[]) => Ask)>

export const TOASTS = {
  queued: (task: string) => `queued: ${cutTask(task)}`,
  bandOption: (problem: string) => `the band draws no prompt bars: ${problem}. /cs shows where it is set.`,
  promptNotDrawn: 'that prompt is not on screen yet',
  scrollRefused: (deny: string) => deny,
  transcriptTail: () => `the transcript is over ${READ_CAP / 1024 / 1024} MiB; the rail lists the prompts of its tail`,
  forcedAtBirth: (mark: string) => `This conversation started at or above its ${mark === '-' ? '' : Math.floor(Number(mark) / 1000) + 'k token '}forced mark. Automatic rotation skipped to avoid a loop.`,
  forceBelowStart: (force: number, startPercent: number) => `the ${force}% fallback mark is below this conversation's starting context (${startPercent}%); not forcing a rotation`,
  rotateFailed: (err: string) => `/rotate did not run: ${err}`,
  clearFailed: (err: string) => `/clear did not run: ${err}`,
  nextStep: (line: string) => `next step: ${line}`,
  noRotation: (refusal: string) => `no rotation in this session: ${refusal}`,
  filterChatFailed: (err: string) => `filter chat update failed: ${err}`,
  finishFailed: (task: string, err: string) => `/finish${task === '' ? '' : ` ${task}`} did not run: ${err}`,
  pressedNotEmptied: (err: string) => `could not empty ${PRESSED}: ${err}`,
  wrapFailed: (err: string) => `/wrap did not run: ${err}`,
  midTurn: (command: string) => `${command} did not run: a turn is running`,
  countDisarmed: '/clear did not run: the handoff is no longer armed',
  countNotLead: "/clear did not run: this conversation is no longer the session's lead",
  countQuestion: '/clear did not run: a question is waiting for an answer',
  countSurvey: '/clear did not run: a survey is waiting above the prompt',
  countSurveyUnseen: '/clear did not run: a survey was waiting above the prompt when the band last drew',
  clearUnseen: 'the count to /clear reached zero unseen: the band above the prompt was not drawn; /clear has run',
  countHidden: '/clear did not run: neither the band nor the hint drew, as under a picker; the clear key returns with the band',
  queueNoBin: 'the launch did not say where cs is (CS_BIN); run cs -queue start from a shell in this session',
  queueModeUnknown: (how: string) => `'${how}' is not a way to run the queue; it is not started`,
  notCompacted: (reason: string) => `the conversation was not compacted (${reason}); the queue is not started`,
  queueStartFailed: (err: string) => `cs -queue start did not run: ${err}`,
  queueStartExited: (code: number, tail: string) => `cs -queue start exited ${code}${tail === '' ? '' : `: ${tail}`}`,
  queueKickFailed: (err: string) => `the queue is armed, but its first turn did not start: ${err}`,
  finishRecordUnread: (dir: string) => `.cs/${dir}/${FINISH_RECORD} is not a record cs wrote; /finish progress is not shown`,
  finishPidUnknown: (err: string) => `cannot tell whether /finish is still running: ${err}`,
} as const

export const LOGS = {
  featuresUnread: (err: string) => `the features word could not be read: ${err}`,
  featuresExited: (base: string, code: number, line: string) => `cs ${base} -features exited ${code}: ${line}`,
  featuresUnreadable: (base: string, record: string) => `cs ${base} -features gave a record the band cannot read: ${record}`,
  featuresNoAnswer: (base: string, err: string) => `cs ${base} -features did not answer: ${err}`,
  transcriptUnread: (err: string) => `the transcript could not be read: ${err}`,
  colorFailed: (color: string, err: string) => `/color ${color} did not run: ${err}`,
  filterChatUnread: (message: string) => `the filter chat setting could not be read: ${message}`,
  settingsExited: (code: number, line: string) => `cs -config list exited ${code}: ${line}`,
  settingsUnreadable: (record: string) => `cs -config list gave a record the band cannot read: ${record}`,
  settingsUnread: (err: string) => `cs's settings could not be read: ${err}`,
  appendExited: (code: number) => `bash exited ${code}`,
  clearUnrecorded: (err: string) => `what became of the automatic /clear could not be written to session.log: ${err}`,
} as const

// What became of the automatic /clear at each main-loop turn that ended with a
// handoff armed: the line the session log keeps of it and, for a /clear that
// was missed, the transcript row that says so, in a toast's words. A /clear
// that ran, a count somebody stopped, a press something overtook, a count that
// already runs, a rotation the person switched off and a conversation that is
// not the lead have no row.
export type ClearRecord = { line: string; row?: string }
const noCount = (why: string): ClearRecord => ({ line: `no count: ${why}`, row: `/clear did not run: ${why}` })
// What a record says where the sender of a prompt or cs's refusal is not known.
const ORIGIN_UNKNOWN = 'origin not given'
const REFUSAL_GONE = 'the refusal has since been taken back'
// What the count's zero was judged on, by the names of the state that holds it.
export type ZeroFlags = { turn: boolean; hint: boolean; band: boolean; bandDrawn: boolean; hintDrawn: boolean; dialogDrawn: boolean; survey: boolean }
export const CLEARS = {
  turnEnded: (reason: string): ClearRecord => ({ line: `turn ended (${reason}), handoff armed` }),
  turnEndFailed: (err: string) => noCount(`the turn's end failed (${err})`),
  disabled: { line: 'no count: rotation disabled (CS_ROTATE_DISABLE=1)' },
  notLead: { line: "no count: not this session's lead" },
  unanswered: (reason: string) => noCount(`turn not answered (${reason})`),
  disarmed: noCount('the handoff is no longer armed'),
  counting: { line: 'no count: one was running as the turn ended' },
  refused: (refusal: string): ClearRecord => ({ line: `no count: control files refused (${refusal})`, row: TOASTS.noRotation(refusal) }),
  started: { line: 'count started' },
  stoppedByPrompt: (origin: string): ClearRecord => ({ line: `count stopped by a prompt (${origin})` }),
  stoppedByClear: { line: 'count stopped by a /clear from elsewhere' },
  stoppedByKey: { line: 'count stopped by the clear key' },
  keyRefused: (toast: string): ClearRecord => ({ line: `clear key: ${toast}`, row: toast }),
  keyOvertaken: { line: 'clear key: a prompt or another press came while cs answered' },
  zeroRefused: (toast: string, flags: ZeroFlags): ClearRecord => ({ line: `${toast} (${Object.entries(flags).map(([name, on]) => `${name}=${on ? 1 : 0}`).join(' ')})`, row: toast }),
  cleared: { line: '/clear ran' },
  clearThrew: (err: string): ClearRecord => ({ line: `/clear threw (${err})`, row: TOASTS.clearFailed(err) }),
  loaded: { line: 'mod loaded with a handoff armed; no count' },
} satisfies Record<string, ClearRecord | ((...args: never[]) => ClearRecord)>

// `what` is the cs command a reply is about: `cs -queue add` or `cs -queue list`.
export const REPLIES = {
  queueNoBin: 'The launch did not say where cs is (CS_BIN); run `cs -queue add "<task>"` from a shell in this session.',
  queueFailed: (what: string, err: string) => `${what} did not run: ${err}`,
  queueExited: (what: string, code: number, tail: string) => tail === '' ? `${what} exited ${code}.` : `${what} exited ${code}.\n${tail}`,
  queued: (task: string) => `Queued: ${task}`,
  csUsage: 'usage: /cs next|prev|first|last|<n>',
  railEmpty: 'the rail has no prompts',
  noneAfter: 'no prompt after this one',
  noneBefore: 'no prompt before this one',
  railCount: (count: number) => `the rail has ${count} ${count === 1 ? 'prompt' : 'prompts'}`,
} as const

export const COMMANDS = {
  queue: { name: 'queue', description: "Add a task to this cs session's walk-away queue, or list it.", argumentHint: '[task]', immediate: true },
  cs: { name: 'cs', description: "Bare: cs's settings panel. next|prev|first|last|<n>: scroll the transcript along the band's rail of prompts.", argumentHint: '[next|prev|first|last|<n>]', immediate: true },
} as const

// The countdown: seconds left, its ticker, and what the band last saw. Module
// state survives a /clear (measured), so every path that ends the countdown
// cancels the ticker; a reload of the mod drops it with its timers.
let left: number | undefined
let ticker: { cancel: () => void } | undefined
let bandIdle = false
// What the count's zero knows of the band, none of it from a render it may
// never get. A mod loaded before this one can answer the band's render
// without passing it on, and the engine's question dialog or a picker such
// as /model's takes the band's place: each way the band's hook is not
// reached (measured on 2.1.322). The hint under the prompt is still raised
// under another mod's band and not under a picker (measured), and the engine
// holds a /clear run under a picker until it closes.
// Each tick asks for a redraw and the engine raises the band 5 to 19 ms later
// (measured), so `bandDrawn`, `hintDrawn` and `dialogDrawn` say which was
// raised since the last tick. `bandSurvey` is the band's own word on a
// survey, as last heard since the count began: nothing else says one is up,
// and a band taken since cannot take the word back, so it is good for that
// count's zero and no later one. A reload resets none of the four: a
// count's start and its first tick set each before a zero reads it, and a
// reload leaves no key under the prompt for the first tick to take.
let bandDrawn = false
let hintDrawn = false
let dialogDrawn = false
let bandSurvey = false
// Whether a turn runs, as each source last said it: the main loop's turn
// events, and the band's and the hint's renders, which also tell a mod loaded
// mid-turn. A turn runs while any says so, so two sites a render apart never
// trade the answer back and forth, and a turn's end on the main loop clears
// all three. A queue started mid-turn reaches its first stop without a prompt
// from the mod.
type Working = { turn: boolean; band: boolean; hint: boolean }
const IDLE: Working = { turn: false, band: false, hint: false }
let working = IDLE
const turnRunning = () => working.turn || working.band || working.hint
// The handoff whose next step the count has toasted, by its text: one toast
// per armed handoff, so a count restarted for the same handoff (a prompt
// stopped it, the next turn's end started it again) says nothing, and the
// successor's own handoff, armed in the same process after the /clear, is
// toasted in its turn.
let stepToastedFor: string | undefined
// Set while the mod's own /clear runs. The marker stays armed until the
// successor's SessionStart consumes it, so the band still offers the button
// meanwhile; a second /clear would end the conversation the handoff started,
// so a press then does nothing.
let clearing = false
// cs's last refusal of this session's control files, toasted once: the band
// asks on every render while a handoff is armed.
let lastRefusal: string | undefined
// Whether cs's last answer on this session's control files was a refusal. Set
// and cleared by every vet (sessionVetted), so the session start's and a chat
// only press's alike; only a passed vet or a reload clears it, never a prompt.
// The filter chat key reads off while it is set: the band's label says what
// cs-filter-chat draws, and cs-filter-chat reads a refused session as off.
let filterChatVetRefused = false
// The records of the automatic /clear on their way to the session log, each
// append after the one before it, and whether one that failed has been said.
let recording: Promise<void> = Promise.resolve()
let recordFailureSaid = false
// The conversation this claude was last found to lead its session with
// (ledFolder); undefined until it is, and in a claude that leads none.
let ledAs: string | undefined
// Counts presses of the clear button: a press acts only if no later press or
// prompt came while cs was answering it.
let pressCount = 0

// Which conversation the turns belong to, and whether it is being judged. A
// conversation that begins past the force threshold did not get there by
// working: forcing it would rotate again as soon as its successor woke
// (measured at 1%). Only a conversation born of a /clear seen in this process
// (`clearSeen`, then `birth`) is judged that way, by the context its first
// turn ended with (`bornForced` or the fallback `startPercent`). Any other new id (a launch, a reload, a
// /resume at 72%) is adopted unjudged, since past the line is exactly where
// the person asked to be rotated. Module state is kept across /clear, which
// is what makes the birth visible.
let adopted: string | undefined
let clearSeen = false
let birth: string | undefined
let startPercent: number | undefined
let bornForced = false
// Whether this load has registered /queue: session.start fires at load, and
// registering the same name again would only replace it.
let registered = false
// The /finish watch: its timer, whether the turn that started it has ended,
// which steps of which runs have been toasted (`<id>:started`,
// `<id>:<outcome>`), the gate the band shows while one runs under a live pid,
// and whether a problem reading the record or the pid has been said.
let finishWatch: { cancel: () => void } | undefined
let finishTurnOver = false
let finishShown = new Set<string>()
let finishGate: { task: string; since: number } | undefined
let finishProblemShown = false

// The features word: what the band's right edge says of the session's feature
// worktrees, as cs last answered, and the task a press finishes ('' for bare
// /finish, which lists them and asks; absent, no press). One reading at a
// time; the idle clock that reads again; the last complaint logged.
export type FeaturesWord = { label: string; finish?: string }
type BandPress = () => void | Promise<unknown>
export type BandEntry =
  // A word's ink colours the whole label, or only its `lead` glyph with the rest dim.
  | { key: string; kind: 'word'; label: string; ink?: { color: string | undefined } | { lead: string; color: string } }
  // A press's ink colours its `lead` glyph or its `tail` glyph; the rest keeps the line's ink.
  | { key: string; kind: 'press'; label: string; onPress: BandPress; ink?: { lead: string; color: string } | { tail: string; color: string | undefined } }
  | { key: string; kind: 'chord'; label: string; action: string; onPress: BandPress }
type BandFacts = {
  featured?: { label: string; onPress?: BandPress }
  countdown?: { seconds: number; ink: string | undefined }
  rotating: boolean
  armed: boolean
  wrapping: boolean
  filterChat?: { on: boolean; onPress: BandPress }
  waiting: number
  gate?: string
  queued: number
  queueRunning: boolean
  // The queue glyph's amber, as the status line draws its queue count.
  queueInk: string
  mail: number
  rotate: BandPress
  wrap: BandPress
  queue: BandPress
}

const QUEUE_GLYPH = '\u25a4'
// The queue press's head: its glyph, its verb and its count.
const QUEUE_COUNT = /^\u25a4 run \d+/
// The filter chat key's switch dot while on.
const FILTER_CHAT_ON = paletteColor('green')

export function buildBandEntries(facts: BandFacts): BandEntry[] {
  const entries: BandEntry[] = []
  if (facts.rotating) entries.push({ key: 'cs-rotate', kind: 'chord', label: facts.armed ? '/clear now' : 'rotate', action: ROTATE_ACTION, onPress: facts.rotate })
  // The grace follows the clear key whose press stops it.
  if (facts.countdown !== undefined) entries.push({ key: 'cs-countdown', kind: 'word', label: `in ${facts.countdown.seconds}s`, ink: { color: facts.countdown.ink } })
  if (facts.wrapping) entries.push({ key: 'cs-wrap', kind: 'chord', label: 'wrap', action: WRAP_ACTION, onPress: facts.wrap })
  // The filter chat key and the queue have no chord: a click presses them, and Enter under the band's focus the queue.
  // Its tail is a switch dot: ● in green while on, ○ in the line's ink while off.
  if (facts.filterChat !== undefined) entries.push({ key: 'cs-filter-chat', kind: 'press', label: facts.filterChat.on ? 'filter chat ●' : 'filter chat ○', onPress: facts.filterChat.onPress, ink: { tail: facts.filterChat.on ? '●' : '○', color: facts.filterChat.on ? FILTER_CHAT_ON : undefined } })
  if (facts.waiting > 0) entries.push({ key: 'cs-queue', kind: 'press', label: `${QUEUE_GLYPH} run ${facts.waiting} queued ${facts.waiting === 1 ? 'task' : 'tasks'}`, onPress: facts.queue, ink: { lead: QUEUE_GLYPH, color: facts.queueInk } })
  // The features word leads what the session is; only a ready feature can be pressed.
  if (facts.featured !== undefined) {
    const { label, onPress } = facts.featured
    entries.push(onPress === undefined ? { key: 'cs-features', kind: 'word', label } : { key: 'cs-features', kind: 'press', label, onPress })
  }
  if (facts.gate !== undefined) entries.push({ key: 'cs-gate', kind: 'word', label: facts.gate })
  if (facts.queued > 0) entries.push({ key: 'cs-queued', kind: 'word', label: `${QUEUE_GLYPH} queue ${facts.queued}${facts.queueRunning ? ' running' : ''}`, ink: { lead: QUEUE_GLYPH, color: facts.queueInk } })
  if (facts.mail > 0) entries.push({ key: 'cs-mail', kind: 'word', label: `mail ${facts.mail}` })
  return entries
}

let featuresWord: FeaturesWord | undefined
let featuresReading = false
let featuresClock: { cancel: () => void } | undefined
let featuresComplaint: string | undefined

// cs's settings as cs resolves them (`cs -config list --porcelain`): each
// key's value, for the records a settings file gave (the session's or this
// machine's). A key the shell pins, or whose value the launch measured, has
// none, so its $.env.get answers: cs puts the environment above the files,
// except a measured theme and background, which a file's pin outranks.
let fileSettings = new Map<string, FileSetting>()
let settingsInFlight: Promise<void> | undefined
let settingsComplaint: string | undefined

// The rail. A prompt is a row of the transcript's live branch; its requestId
// is the id the engine drew its UserMessage row under, once seen. `text` is
// its first line as the rail shows it, cut to RAIL_TEXT_CHARS; `line` is
// that whole line, which the typeahead searches.
export type Prompt = { uuid: string; text: string; line: string }
// How much of a prompt's first line a tick carries as its text.
export const RAIL_TEXT_CHARS = 80
// The fewest cells before the rail that name a prompt.
const RAIL_LABEL_MIN = 10
// The most prompts the typeahead lists after `/cs `.
export const PROMPT_ROWS = 8
// The words /cs takes beside a number, and what each scrolls to.
const RAIL_WORDS: readonly { word: string; goes: string }[] = [
  { word: 'next', goes: 'the prompt after the one being read' },
  { word: 'prev', goes: 'the prompt before the one being read' },
  { word: 'first', goes: 'the first prompt' },
  { word: 'last', goes: 'the newest prompt' },
]
// `$.fs.read` refuses a file over this; a longer transcript is read from its tail.
const READ_CAP = 4 * 1024 * 1024
// What the transcript last read held, and the file it was: the file is parsed
// again only when its size or mtime moved.
let railFile: { path: string; size: number; mtimeMs: number } | undefined
let prompts: Prompt[] = []
// Row key (a uuid's first four groups, or the id itself) -> the requestId the
// engine last drew that row under and the row's first line, from the
// UserMessage renders; requestId -> the latest non-null onScreen report.
let drawnRows = new Map<string, { requestId: string; text: string }>()
let shown = new Map<string, { first: number; last: number; of: number }>()
// Prompts a jump was refused for, by uuid; whether that, a prompt no row has
// drawn yet, and a transcript read from its tail have been said this session.
let denied = new Set<string>()
let denySaid = false
let notYetSaid = false
let tailSaid = false
// The prompt the band last drew thick, and whether a redraw for a moved read
// prompt is already scheduled.
let drawnRead = -1
let redrawPending = false
// cs's prompt-bar settings as the last band draw read them (readBandOptions):
// whether it draws the bars at all, the prompt it names, `latest` (the
// newest) or `read` (the one being read), and the most bars it draws before
// the prompts past them fold into `…N` or `M…`. A value the band cannot draw
// leaves it without bars (undefined) and the rest of the band running; the
// lead's band says so once a value.
type BandOptions = { prompts: boolean; prompt: 'latest' | 'read'; bars: number }
let bandOptions: BandOptions | undefined
let bandProblemSaid: string | undefined
let filterChatPressPending: Promise<void> | undefined
let filterChatComplaint: string | undefined

// The keys under the prompt, as the band's last evaluation left them: the
// footer's two sites are raised with neither the survey nor the handoff the
// keys depend on, so the band, which is, decides for them. With the keys go
// whether filter chat is on, which adds its label to the footer's modes, and
// the width the status line last recorded.
type Footer = { keys: BandEntry[]; filterChat: boolean; statusWidth: number | undefined }
const NO_FOOTER: Footer = { keys: [], filterChat: false, statusWidth: undefined }
let footer = NO_FOOTER
// What the three sites last learned of the screen, each from its own event:
// its width and layout from any of them, the mode labels from their site
// (undefined while another mod draws a tree of its own in their place: what
// it takes of the status line's row this mod cannot know), the hint from its
// site (undefined until it first draws). The keys' one route is read from
// this record and the footer's (routeNow), so the three sites agree on where
// they draw, and a site that learns something new draws all three again.
type Screen = { columns: number | undefined; fullscreen: boolean; modes: readonly string[] | undefined; hint: string | undefined }
const NO_SCREEN: Screen = { columns: undefined, fullscreen: false, modes: [], hint: undefined }
let screen = NO_SCREEN
// The clock that reads the status line's width again while it can move the
// keys, and whether a redraw for a changed footer is already scheduled.
let footerWatch: { cancel: () => void } | undefined
let footerRedraw = false
let ownPid: string | undefined
let pidAsks = 0
let pidAsking = false

export function register(on: On) {
  footer = NO_FOOTER; screen = NO_SCREEN; footerWatch = undefined; footerRedraw = false; ownPid = undefined; pidAsks = 0; pidAsking = false
  bandOptions = undefined
  bandProblemSaid = undefined
  filterChatPressPending = undefined
  filterChatComplaint = undefined
  // A (re)load has no countdown: the engine cancelled the old one's timers.
  left = undefined; ticker = undefined; bandIdle = false; working = IDLE; stepToastedFor = undefined; adopted = undefined; clearSeen = false; clearing = false; birth = undefined; startPercent = undefined; bornForced = false; registered = false
  finishWatch = undefined; finishTurnOver = false; finishShown = new Set(); finishGate = undefined; finishProblemShown = false
  lastRefusal = undefined
  filterChatVetRefused = false
  recording = Promise.resolve(); recordFailureSaid = false
  ledAs = undefined
  featuresWord = undefined; featuresReading = false; featuresClock = undefined; featuresComplaint = undefined
  fileSettings = new Map(); settingsInFlight = undefined; settingsComplaint = undefined
  railFile = undefined; prompts = []; drawnRows = new Map(); shown = new Map(); denied = new Set(); denySaid = false; notYetSaid = false; tailSaid = false; drawnRead = -1; redrawPending = false
  on('session.start', async ($, e, next) => {
    if (!registered) {
      registered = true
      await $.command.register(COMMANDS.queue)
      await $.command.register(COMMANDS.cs)
    }
    void recordLoad($)
    await refreshRail($)
    readFeaturesLater($)
    readSettingsLater($)
    // Only in a cs session; anywhere else the mod stays silent. Nor while git
    // tracks the session's control files: the heartbeat would change them.
    const folder = (await ledFolder($)) ?? e.cwd
    if ((await $.fs.exists(`${folder}/.cs/local`)) && (await isCsSession($, folder)) && (await sessionVetted($, folder))) {
      await $.fs.write(`${folder}/${HEARTBEAT}`, `${new Date().toISOString()}\n`)
    }
    return next(e)
  })

  // `/queue <task>` runs `cs -queue add` by the path the launch exported;
  // `/queue` alone runs `cs -queue list`. The child inherits the claude
  // process's environment, and CLAUDE_SESSION_META_DIR there picks the queue.
  // Registered immediate, so the hook may run while a turn streams: it reads
  // nothing of the turn. cs is the judge of the task: whatever it refuses
  // (an empty or multi-line body) comes back as its own stderr.
  on('command.run', { command: 'queue' }, async ($, e) => {
    const task = e.args.trim()
    const argv = task === '' ? ['-queue', 'list'] : ['-queue', 'add', e.args]
    const bin = await $.env.get("CS_BIN")
    if (!bin) return { text: REPLIES.queueNoBin }
    const what = `cs ${argv.slice(0, 2).join(' ')}`
    let result: { exitCode: number; stdout: string; stderr: string }
    try {
      result = await $.process.run([bin, ...argv])
    } catch (err) {
      return { text: REPLIES.queueFailed(what, String(err instanceof Error ? err.message : err)) }
    }
    if (result.exitCode !== 0) {
      const tail = result.stderr.split('\n').filter(l => l.trim() !== '').slice(-5).join('\n')
      return { text: REPLIES.queueExited(what, result.exitCode, tail) }
    }
    if (task !== '') {
      // The command's text lands in the transcript, which a running turn
      // scrolls past; the toast under the prompt confirms the add where the
      // person is looking. One line, so a long task is cut.
      $.ui.toast(TOASTS.queued(task))
      return { text: REPLIES.queued(task) }
    }
    const queuedHeading = /^Queued \((\d+)\)$/m.exec(result.stdout)
    if (queuedHeading && !(await queueRunning($))) void offerToStart($, bin, Number(queuedHeading[1]))
    return { text: result.stdout.trimEnd() }
  })

  // `/cs next|prev|first|last|<n>` scrolls the transcript to a prompt of the
  // rail, counted from the one being read. Immediate: a typed command answers
  // the person's own input, which is when the engine lets a plugin move a
  // transcript row, mid-turn too. A move answers with no text: a transcript
  // row of its own would grow the transcript under the view it just moved.
  // Bare /cs is the cs panel's and goes on to the next hook; the panel's own
  // hook hands an argument on, so the two answer alike in either order.
  on('command.run', { command: 'cs' }, async ($, e, next) => {
    const asked = e.args.trim()
    if (asked === '') return next(e)
    const count = prompts.length
    const current = readIndex()
    let target: number
    if (asked === 'next') target = current + 1
    else if (asked === 'prev') target = current - 1
    else if (asked === 'first') target = 0
    else if (asked === 'last') target = count - 1
    else if (/^\d+$/.test(asked)) target = Number(asked) - 1
    else return { text: REPLIES.csUsage }
    if (count === 0) return { text: REPLIES.railEmpty }
    if (asked === 'next' && target >= count) return { text: REPLIES.noneAfter }
    if (asked === 'prev' && target < 0) return { text: REPLIES.noneBefore }
    if (target < 0 || target >= count) return { text: REPLIES.railCount(count) }
    await jumpTo($, target)
    return {}
  })

  // After `/cs ` the prompt box's typeahead lists where the command can go:
  // the rail words the typed word starts, then the prompts it names by number
  // or by a word of their first line. Taking a row writes the word or the
  // number in place of what was typed. The rows go after the ones this hook
  // was handed, and any other draft passes through as it came.
  on('prompt.autocomplete', async (_$, e, next) => {
    const handed = await next(e)
    const mine = promptRows(prompts, e.text, e.start, e.token)
    return mine.length === 0 ? handed : { suggestions: [...handed.suggestions, ...mine] }
  })

  // The end of a turn is the one moment a rotation can be started for the
  // person: the answer is in, nothing runs. An aborted or errored turn is no
  // place to start one, and a subagent's turn ends in the same event. A
  // press's /rotate runs in the main loop's next turn, so that turn's end,
  // whatever ended it, is where the press is over.
  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined) {
      // Asked beside the steps below, not ahead of them: the line is written
      // even when one of them never returns, and the footer does not wait.
      const armed = recordTurnEnd($, e.reason)
      // Read before anything is waited for: a count that runs as the turn ends
      // goes on, whatever ended the turn, and can clear before the steps below
      // are through. That turn's end misses no /clear.
      const counting = ticker !== undefined
      const missed = (record: ClearRecord) => recordNoCount($, armed, counting ? CLEARS.counting : record)
      try {
        await changeFooter($, () => { working = IDLE })
        finishTurnOver = true
        await clearPressed($)
        await refreshRail($)
        readFeaturesLater($)
        // The rotation below is decided from cs's current answer, so this
        // read is waited for; the turn is over, nothing paints meanwhile.
        await readSettings($)
        await forceRotation($, e.reason, missed)
      } catch (err) {
        missed(CLEARS.turnEndFailed(String(err)))
        throw err
      }
    }
    return next(e)
  })

  // /finish is a skill: this fires when it is typed, and when `cs <base>
  // -finish` launches a conversation on it. Its turn runs cs's integrate and
  // retire, and the watch follows the record cs writes meanwhile, until that
  // turn is over and nothing runs.
  on('skill.prompt', { skill: 'finish' }, async ($, e, next) => {
    finishTurnOver = false
    if (!finishWatch) await watchFinish($)
    return next(e)
  })

  // A prompt entering the session, from anywhere, means the conversation is
  // not done with: the countdown stops and the prompt goes through untouched.
  on('prompt.submit', async ($, e, next) => {
    if (ticker) {
      stopCountdown($)
      // A Claude Code that names no origin must not fail the prompt over its record.
      recordClear($, CLEARS.stoppedByPrompt(e.origin?.kind ?? ORIGIN_UNKNOWN))
    }
    // A new turn asks afresh, as the Stop hook says it afresh each turn: the
    // band draws the handoff again, and its press asks cs before it clears.
    // A press still waiting on cs is dropped.
    lastRefusal = undefined
    pressCount += 1
    return next(e)
  })

  // A /clear from anywhere else (typed, another plugin) ends the conversation
  // the count belongs to, so the timer must not outlive it, and makes the
  // next conversation a birth; a run the engine refuses makes nothing.
  on('command.run', { command: 'clear' }, async ($, e, next) => {
    clearSeen = true
    if (ticker) {
      stopCountdown($)
      recordClear($, CLEARS.stoppedByClear)
    }
    let result
    try {
      result = await next(e)
    } catch (err) {
      clearSeen = false
      throw err
    }
    // The rail is the conversation's: the next one starts with none, and
    // reads its own transcript as its first turn ends.
    railFile = undefined; prompts = []; drawnRows = new Map(); shown = new Map(); denied = new Set(); drawnRead = -1
    $.ui.invalidate('ui.render')
    return result
  })

  // A turn that starts from a prompt is work after any wrap that finished: the
  // marker that wrap left no longer describes the conversation. A continuation
  // (no prompt, as a Stop hook's feedback starts one) is the wrap's own turn.
  // A main-loop turn rereads cs's settings, so one changed while idle counts
  // from the next prompt, the rotation its end may force included.
  on('turn.start', async ($, e, next) => {
    if (e.agentId === undefined) {
      await changeFooter($, () => { working = { ...working, turn: true } })
      readSettingsLater($)
    }
    if (e.text !== '') await clearWrapped($)
    return next(e)
  })

  // Every prompt row the engine draws passes through untouched; what it is
  // drawn under, and what of it is on screen, is kept for the rail. The
  // composer's echo draws first under `placeholder`, the real id on the next
  // render (measured), so that id binds nothing. A `null` report on a row's
  // first render is the row not laid out yet (measured): nothing changes. A
  // `null` after a report is the row drawn outside the viewport: its report
  // goes, as the contract's own example does. A report that moves the read
  // prompt redraws the band from a timer: an invalidate inside a render is a
  // render loop.
  on('ui.render', { component: 'UserMessage' }, async ($, e, next) => {
    if (e.requestId !== 'placeholder') {
      drawnRows.set(rowKey(e.requestId), { requestId: e.requestId, text: firstLine(e.props.text) })
      if (e.props.onScreen) shown.set(e.requestId, e.props.onScreen)
      else if (e.props.onScreen === null) shown.delete(e.requestId)
      if (!redrawPending && bandOptions?.prompts === true && prompts.length > 1 && namedIndex() !== drawnRead) {
        redrawPending = true
        $.clock.after(0, () => { redrawPending = false; $.ui.invalidate('ui.render') })
      }
    }
    return next(e)
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    bandDrawn = true
    // The engine does not raise the band while a question dialog is open
    // (measured): a band raised after one says the question is answered.
    dialogDrawn = false
    bandSurvey = e.props.hasSurvey
    const drawn = await next(e)
    try {
      // The band draws in a new conversation before any of its turns end, so
      // the birth is settled here: a later /resume is not mistaken for it.
      const id = await $.session.id()
      await noteConversation($, id)
      // A survey owns the band; a running turn cannot be rotated out of.
      await noteScreen($, viewOf(e.viewport), { band: e.props.isWorking })
      bandIdle = !e.props.hasSurvey && !e.props.isWorking
      // The /finish gate's word draws mid-turn, since the gate runs inside one,
      // whatever else the band has to say.
      const gate = await gateWord($)
      // The band draws on every redraw and asks cs nothing: it shows the last
      // answer cs gave (sessionVetted), which every step that acts asks afresh.
      // An armed handoff makes the rotation due at any context.
      const handoff = lastRefusal === undefined && (await handoffArmed($))
      const armed = bandIdle && handoff
      const due = handoff || (await rotateDue($, id))
      let rotating = bandIdle && due
      // Tasks queued and nothing running them, at any context, draw the start
      // key; an armed handoff draws its clear key alone. Tasks queued that the
      // start key does not offer (the queue runs them, a turn runs, or the
      // clear key stands alone) are said, not pressed.
      const queue = e.props.hasSurvey ? 0 : await queueLength($)
      const queueStarted = queue > 0 && (await queueRunning($))
      let waiting = !bandIdle || armed || queueStarted ? 0 : queue
      let queued = waiting > 0 ? 0 : queue
      // Mail from other sessions that `cs -msg` has not read yet.
      let mail = e.props.hasSurvey ? 0 : await unreadMail($)
      // The rail draws, once CS_BAND_PROMPTS turns it on, whenever the
      // conversation has two prompts to move between, a turn running or not,
      // under the same ownership as the keys; its bars draw not at all while a
      // prompt-bar setting is bad, which the lead's band says once a value.
      const read = await readBandOptions($)
      bandOptions = 'problem' in read ? undefined : read
      if (!('problem' in read)) bandProblemSaid = undefined
      else if (read.problem !== bandProblemSaid && (await ownsRotation($))) {
        bandProblemSaid = read.problem
        $.ui.toast(TOASTS.bandOption(read.problem))
      }
      const bars = bandOptions?.bars
      let railing = !e.props.hasSurvey && prompts.length > 1 && bandOptions?.prompts === true
      // The features word leads what the session is, at the line's right; a
      // running gate already names the feature it lands.
      let featured = !e.props.hasSurvey && gate === undefined ? featuresWord : undefined
      // The filter chat key draws mid-turn too: the switch works while a turn
      // runs, and a reader wants it where it was. A survey or an armed handoff
      // takes the row.
      let filterChatEligible = !e.props.hasSurvey && !armed
      if ((rotating || waiting > 0 || queued > 0 || mail > 0 || railing || featured || filterChatEligible) && !(await ownsRotation($))) { rotating = false; waiting = 0; queued = 0; mail = 0; railing = false; featured = undefined; filterChatEligible = false }
      // cs-filter-chat reads its setting under the conversation's cwd, so the
      // key draws only while that is the session's folder: anywhere else the
      // two mods would read different files.
      if (filterChatEligible) {
        const folder = await sessionFolder($)
        const cwd = await $.session.cwd()
        if (folder !== cwd && (await resolvedPath($, folder)) !== (await resolvedPath($, cwd))) filterChatEligible = false
      }
      // The named tick is remembered on every path, drawn or not, so a row's
      // report that moves nothing visible schedules no redraw.
      const named = namedIndex()
      drawnRead = named
      const hasContent = rotating || waiting > 0 || queued > 0 || mail > 0 || gate !== undefined || railing || featured !== undefined
      if (!hasContent && !filterChatEligible) { await postFooter($, [], false); return drawn }
      // Listing /filter-chat reads availability without queuing a command or adding a status row.
      const offersFilterChat = filterChatEligible && (await $.command.list()).some(command => command.name === 'filter-chat' && command.source === 'plugin' && command.plugin === 'cs-filter-chat')
      if (!hasContent && !offersFilterChat) { await postFooter($, [], false); return drawn }
      const wrapped = rotating && !armed && (await wrapFinished($))
      const chords = await boundChords($)
      const own = paletteColor(await sessionColor($))
      const { Box, Text, Button } = await $.ui.resolve(e)
      const wrapping = rotating && !armed && !wrapped
      const finish = featured?.finish
      const { bg, theme } = await themeAndBackground($)
      const filterChat = offersFilterChat && !filterChatVetRefused && (await readFilterChat($))
      const entries = buildBandEntries({
        featured: featured === undefined ? undefined : { label: featured.label, onPress: finish === undefined || !bandIdle ? undefined : () => pressFinish($, finish) },
        countdown: armed && left !== undefined ? { seconds: left, ink: await rampColor($, left) } : undefined,
        rotating, armed, wrapping, waiting, gate, queued, queueRunning: queueStarted, mail,
        queueInk: amberColor(bg, theme),
        filterChat: offersFilterChat ? { on: filterChat, onPress: () => pressFilterChat($) } : undefined,
        rotate: armed ? () => pressClear($) : () => pressRotate($),
        wrap: () => askToWrap($),
        queue: () => pressQueueStart($),
      })
      const rail = railing && bars !== undefined ? { prompts, named, denied, bars, jump: (i: number) => jumpTo($, i) } : undefined
      await postFooter($, entriesAt(entries, 'footer'), filterChat)
      // Where the footer cannot draw the keys they stay on the band, as before
      // they had a place under the prompt.
      return drawBand({ drawn, entries: routeNow() === 'band' ? entries : entriesAt(entries, 'band'), chords, own, bodyColumns: e.props.bodyColumns, surface: e.surface, rail }, { Box, Text, Button })
    } catch (err) {
      // An evaluation that throws takes the keys of the one before it from
      // under the prompt: nothing vouches for them any more.
      await clearFooter($)
      throw err
    }
  })

  // The keys at the right end of the permission notice's row, where the status
  // line leaves them room (keysRoute). SessionMode draws at the right end of
  // the row above, the status line's: a box of no width there holds the keys
  // one row down, flush right, and takes no row of its own (measured on
  // 2.1.322; a tree drawn in the flow takes a third footer row once the
  // status line is long).
  on('ui.render', { component: 'SessionMode' }, async ($, e, next) => {
    const drawn = await next(e)
    await noteScreen($, { ...viewOf(e.viewport), modes: drawn.type === 'engine' ? e.props.modes : undefined })
    if (routeNow() !== 'notice-right') return drawn
    const { Box, Text, Button } = await $.ui.resolve(e)
    return (
      <Box flexDirection="row">
        {drawn}
        <Box width={0} height={1}>
          <Box position="absolute" right={0} top={1}>{drawFooterKeys(liveKeys(), { Box, Text, Button })}</Box>
        </Box>
      </Box>
    )
  })

  // The engine's question dialog draws as the engine's; the count's zero
  // reads that one was up.
  on('ui.render', { component: 'AskUserQuestion' }, async ($, e, next) => {
    dialogDrawn = true
    return next(e)
  })

  // Where they have no room there, the keys stand in the notice's row in
  // place of its cycle hint: the engine keeps the notice and joins the two.
  on('ui.render', { component: 'PromptHint' }, async ($, e, next) => {
    hintDrawn = true
    const drawn = await next(e)
    await noteScreen($, { ...viewOf(e.viewport), hint: e.props.hint }, { hint: e.props.isWorking })
    if (routeNow() !== 'inline') return drawn
    const { Box, Text, Button } = await $.ui.resolve(e)
    return drawFooterKeys(liveKeys(), { Box, Text, Button })
  })

  // A rail tick never takes the band's focus ring: the ring draws as an
  // inverted block that reads as part of the rail, and the band's keyboard
  // route along the rail is /cs. The band's other buttons keep it.
  on('ui.focus', { component: 'AbovePrompt', plugin: 'cs' }, async ($, e, next) => {
    if (e.element?.startsWith('cs-rail-')) return { deny: 'cs: the rail takes clicks and /cs, not the focus ring' }
    return next(e)
  })
}

// What the band's line is drawn from, as the AbovePrompt handler read it: the
// engine's own tree, the entries, the bound chords by action, the session
// colour, and the rail when CS_BAND_PROMPTS draws one.
export type BandView = {
  drawn: RenderElement
  entries: BandEntry[]
  chords: Record<string, string>
  own: string | undefined
  bodyColumns: number
  surface: RenderSurface
  rail?: { prompts: Prompt[]; named: number; denied: Set<string>; bars: number; jump: (i: number) => Promise<void> }
}
export type BandElements = Pick<ReturnType<EngineInterface['ui']['resolve']>, 'Box' | 'Text' | 'Button'>

// The words that leave an overrunning line first, first to last, each only as
// a word: a features word that can be pressed is a press and stays. After
// them the shared chord prefix goes. The countdown, the presses and the
// chords leave only whole: last (LEAVE_ORDER), or earlier where what the line
// would draw of them says nothing (mutedBy).
const DROP_ORDER = ['cs-mail', 'cs-queued', 'cs-features', 'cs-gate']

// Which side of the line each entry draws on: the actions, what a chord or a
// press does now, at the left; what the session is, at the
// right edge beside the rail. The line's free cells stand between the two.
type Zone = 'actions' | 'status'
const ZONES = new Map<string, Zone>([
  ['cs-rotate', 'actions'], ['cs-countdown', 'actions'], ['cs-wrap', 'actions'], ['cs-filter-chat', 'actions'], ['cs-queue', 'actions'], ['cs-queued', 'actions'],
  ['cs-features', 'status'], ['cs-gate', 'status'], ['cs-mail', 'status'],
])
// The cells between two entries of a zone, and the fewest between the zones.
const GAP = 3
const SEP = ' '.repeat(GAP)
// Between the keys (the chords and the clear key's countdown) and the presses
// and words after them, in the same cells as SEP.
const KEYS_END = ' \u00b7 '

// The entries of each zone, in the line's order.
function zonesOf<T extends BandEntry>(entries: T[]): Record<Zone, T[]> {
  const zones: Record<Zone, T[]> = { actions: [], status: [] }
  for (const entry of entries) {
    const zone = ZONES.get(entry.key)
    if (zone === undefined) throw new Error(`cs: the band has no zone for ${entry.key}`)
    zones[zone].push(entry)
  }
  return zones
}

// The chords that share a prefix (`ctrl+x 1`, `ctrl+x 2`): the prefix, and
// each chord's own key after it, or the chord whole when they differ.
function chordSpelling(entries: BandEntry[], chords: Record<string, string>) {
  const prefix = sharedPrefix(entries.flatMap(entry => entry.kind === 'chord' ? [chords[entry.action]] : []))
  return {
    prefix,
    spelled: (action: string) => {
      const chord = chords[action]
      return chord === undefined ? undefined : prefix === undefined ? chord : chord.slice(prefix.length + 1)
    },
  }
}

const firstChordOf = (entries: BandEntry[], chords: Record<string, string>) =>
  entries.findIndex(entry => entry.kind === 'chord' && chords[entry.action] !== undefined)

// An entry as the fitted line draws it: a chord with no room for its word
// draws as its key alone.
export type FittedEntry = BandEntry & { keyOnly?: true }

// What the words take, in cells, as the tree draws them: in each zone a
// separator between entries, the prefix once before the first bound chord
// with its one-cell margin, each chord's key with its one-cell margin, then
// the label; and the fewest cells between the zones when both draw.
// `spelling` is the whole line's: a cut that leaves fewer chords keeps them
// spelled as the full line spells them.
type ChordSpelling = ReturnType<typeof chordSpelling>
function wordCellsOf(entries: FittedEntry[], chords: Record<string, string>, { prefix, spelled }: ChordSpelling, prefixed: boolean): number {
  const cellsOfZone = (zone: FittedEntry[]) => {
    const firstChord = firstChordOf(zone, chords)
    return cellWidth(zone.map((entry, index) => {
      const chord = entry.kind === 'chord' ? spelled(entry.action) : undefined
      const keyed = chord === undefined ? entry.label : entry.keyOnly ? chord : `${chord} ${entry.label}`
      return `${index === firstChord && prefixed && prefix !== undefined ? `${prefix} ` : ''}${keyed}`
    }).join(SEP))
  }
  const { actions, status } = zonesOf(entries)
  const actionCells = cellsOfZone(actions)
  const statusCells = cellsOfZone(status)
  return actionCells + statusCells + (actionCells > 0 && statusCells > 0 ? GAP : 0)
}

// The keepers whose words are free text, shortened first to last before any
// chord loses its word, each no shorter than one cell and `…`.
const SHORTEN_ORDER = ['cs-features', 'cs-queue']
const SHORTEST_CELLS = 2

// The entries that leave whole, first to last, once the words are short and
// every bound chord is its key: the countdown's free text before the actions,
// the presses before the chords, the filter chat key the last press to go.
// Only chords are left after them.
const LEAVE_ORDER = ['cs-countdown', 'cs-features', 'cs-queue', 'cs-filter-chat']

// The entries a line of `room` cells draws, and whether it spells the chord
// prefix. The engine's Buttons never shrink, so a line wider than its room
// would squeeze the band's Texts to a cell each and wrap them down: the band
// draws one line. While it overruns, the entries leave in LEAVE_ORDER, then
// the chords right to left, and the line is fitted again from what stays, so
// a chord left after one leaves takes its word back when it fits. A Button
// that leaves the tree takes its chord with it, so the chords leave last. An
// unbound chord has no key to fall back to: the last one cuts its word to end
// in `…` before it leaves. An entry that says nothing as fitted (mutedBy)
// leaves first, overrun or not, and the line is fitted again without it.
export function fitBand(all: BandEntry[], chords: Record<string, string>, room: number): { entries: FittedEntry[]; prefixed: boolean } {
  const spelling = chordSpelling(all, chords)
  for (let kept = all; ;) {
    const fitted = shortenBand(kept, chords, spelling, room)
    const mute = mutedBy(fitted.entries, kept)
    if (mute !== undefined) {
      kept = kept.filter(entry => entry.key !== mute)
      continue
    }
    const excess = wordCellsOf(fitted.entries, chords, spelling, fitted.prefixed) - room
    const last = fitted.entries[fitted.entries.length - 1]
    if (excess <= 0 || last === undefined) return fitted
    const leaving = LEAVE_ORDER.find(key => fitted.entries.some(entry => entry.key === key))
    if (leaving === undefined) {
      if (last.kind !== 'chord') throw new Error(`cs: the band left ${last.key} for last, where only chords stay`)
      const keep = (last.keyOnly ? 0 : cellWidth(last.label)) - excess
      if (keep >= 1) return { entries: [...fitted.entries.slice(0, -1), { ...last, label: cutToCells(last.label, keep) }], prefixed: false }
    }
    kept = kept.filter(entry => entry.key !== (leaving ?? last.key))
  }
}

// The entry a fitted line draws that says nothing, which leaves before the
// line is fitted again: a status word cut shorter than its head, the words
// before its first ` · `, and `…`, which names nothing (`1…` of `1 feature ·
// fix-auth ready`); then the countdown beside a clear key drawn bare (`1   in
// 18s` counts down to nothing the line names, so it leaves before
// `/clear now` loses its word). The cut word goes first: the cells it took
// may be what bared the key. `kept` holds each entry's whole label.
function mutedBy(fitted: FittedEntry[], kept: BandEntry[]): string | undefined {
  const stub = fitted.find(entry => {
    if (ZONES.get(entry.key) !== 'status') return false
    const whole = kept.find(k => k.key === entry.key)?.label
    if (whole === undefined) throw new Error(`cs: the band fitted ${entry.key}, an entry it was not given`)
    const head = whole.split(' · ')[0] ?? whole
    return entry.label !== whole && cellWidth(entry.label) < cellWidth(head) + 1
  })
  if (stub !== undefined) return stub.key
  const bareClear = fitted.some(entry => entry.key === 'cs-rotate' && entry.keyOnly)
  return bareClear && fitted.some(entry => entry.key === 'cs-countdown') ? 'cs-countdown' : undefined
}

// The entries of a line of `room` cells before any leaves whole: each step
// runs only while the line still overruns. Words leave (DROP_ORDER, then the
// prefix); the features and queue words shorten (SHORTEN_ORDER); bound chords
// fall back to their key alone, right to left, so the actions outlive the
// free text. What it returns may still overrun.
function shortenBand(all: BandEntry[], chords: Record<string, string>, spelling: ChordSpelling, room: number): { entries: FittedEntry[]; prefixed: boolean } {
  const over = (entries: FittedEntry[], prefixed: boolean) => wordCellsOf(entries, chords, spelling, prefixed) - room
  let entries: FittedEntry[] = all
  for (const key of DROP_ORDER) {
    if (over(entries, true) <= 0) return { entries, prefixed: true }
    entries = entries.filter(entry => entry.key !== key || entry.kind !== 'word')
  }
  if (over(entries, true) <= 0) return { entries, prefixed: true }
  for (const key of SHORTEN_ORDER) {
    const excess = over(entries, false)
    if (excess <= 0) return { entries, prefixed: false }
    entries = entries.map(entry => {
      const cells = cellWidth(entry.label)
      return entry.key !== key || cells <= SHORTEST_CELLS ? entry : { ...entry, label: shortened(entry.label, Math.max(SHORTEST_CELLS, cells - excess)) }
    })
  }
  for (let i = entries.length - 1; i >= 0; i--) {
    if (over(entries, false) <= 0) return { entries, prefixed: false }
    entries = entries.map((entry, j) => (j === i && entry.kind === 'chord' && spelling.spelled(entry.action) !== undefined ? { ...entry, keyOnly: true } : entry))
  }
  return { entries, prefixed: false }
}

export function drawBand(v: BandView, el: BandElements): RenderElement {
  const { Box, Text, Button } = el
  const { chords, own } = v
  // The line starts two cells in; the words have the rest.
  const room = v.bodyColumns - 2
  // A rail keeps its least, the named bar alone, the older prompts folded
  // into `…N ` before it and the newer into ` M…` after it, and the three
  // cells before it: the words fit what that leaves, so the status words drop
  // and the keys shorten before the rail goes. The actions outrank the rail:
  // where the words beside its least lose an action the whole line would
  // keep, they fit the whole line, and the rail takes what they leave, or
  // nothing. An action the whole line drops too (the count beside a bare
  // clear key) is no reason for the rail to go, nor is a word the band drops
  // (the queue word draws among the actions, but leaves before the rail).
  const reserved = v.rail === undefined ? 0 : railCells(v.rail.prompts.length, leastWindow(v.rail.named)) + GAP
  const actionKeys = (all: BandEntry[]) => zonesOf(all).actions.filter(entry => entry.kind !== 'word' || !DROP_ORDER.includes(entry.key)).map(entry => entry.key)
  const besideRail = fitBand(v.entries, chords, room - reserved)
  const keptActions = actionKeys(besideRail.entries)
  const wholeLine = fitBand(v.entries, chords, room)
  const { entries, prefixed } = actionKeys(wholeLine.entries).every(key => keptActions.includes(key)) ? besideRail : wholeLine
  // The Buttons carry no hotkey: a bare digit pressed them from an empty
  // composer, where a digit typed as the answer to a numbered question
  // belongs. A chord bound to each Button's action presses it instead, and
  // the engine draws a Button with no hotkey as its label alone, so the key
  // is spelled beside it, and only when keybindings.json binds one. Chords
  // that share a prefix (`ctrl+x 1`, `ctrl+x 2`) spell it once, bold in the theme's light gray, and
  // each Button its own key; chords that differ are spelled whole.
  const spelling = chordSpelling(v.entries, chords)
  const { spelled } = spelling
  const prefix = prefixed ? spelling.prefix : undefined
  const key = (action: string) => {
    const text = spelled(action)
    return text !== undefined && <Box marginRight={1}><Text bold color={own}>{text}</Text></Box>
  }
  // A chord with no room for its word is its key alone, still the Button its
  // action presses; fitBand keys only a bound chord.
  const keyButton = (entry: Extract<BandEntry, { kind: 'chord' }>) => {
    const text = spelled(entry.action)
    if (text === undefined) throw new Error(`cs: the band drew ${entry.key} as a key it has no chord for`)
    return <Button key={entry.key} action={entry.action} plain label={text} onPress={entry.onPress}><Text bold color={own}>{text}</Text></Button>
  }
  // What the words take, in cells, so the rail knows what the line leaves it.
  const wordCells = wordCellsOf(entries, chords, spelling, prefixed)
  // The rail: one upright bar per prompt, flush at the line's right edge, `┃`
  // for the one the band names, `┆` for one a jump was refused, `│`
  // otherwise (side by side, flat ticks run together into one line), each a
  // Button (the named one a Text, as dim as the rest: there is nowhere to
  // jump, and its heavier stroke alone marks it). It draws at most
  // CS_BAND_BARS bars in what the line leaves after the inset, the gaps and
  // the words, always the named one among them (railTicks); the older prompts
  // collapse into one `…N` run, a cell before the first bar, and any newer
  // than the drawn bars into one `M…` run, a cell after the last. The named
  // tick is remembered so a report that moves it can redraw the band.
  const budget = room - (wordCells > 0 ? GAP + wordCells : 0)
  const rail = v.rail
  const shown = rail === undefined ? undefined : railTicks(rail.prompts.length, budget, rail.bars, rail.named)
  const ticks = rail === undefined || shown === undefined ? undefined : { ...rail, ...shown }
  const drawnTick = (i: number) => ticks !== undefined && i >= ticks.from && i < ticks.to
  // Left of the rail, GAP cells before it so the `…N` run never reads as
  // the cut name's own `…`, the band names a prompt in what the line leaves:
  // the newest or the one being read (CS_BAND_PROMPT), or the one under the
  // pointer. Too little left to name one names none.
  const railWidth = ticks === undefined ? 0 : railCells(ticks.prompts.length, ticks)
  const labelRoom = ticks === undefined ? 0 : budget - railWidth - GAP
  const labeled = labelRoom >= RAIL_LABEL_MIN
  // A bar under the pointer swaps its prompt in over the named one, on the
  // terminal only: the desktop app paints a card over a line without hiding
  // what is under it, so both prompts would show at once.
  const hovering = labeled && v.surface === 'terminal'
  const name = (prompts: Prompt[], i: number) => {
    const p = prompts[i]
    if (p === undefined) throw new Error(`cs: the band named prompt ${i} of ${prompts.length}`)
    return `#${i + 1} ${p.text}`
  }
  // The name is as wide as the widest prompt it can show, the named one or a
  // drawn bar's under the pointer, and no wider than the room: a name sized
  // to the one it shows would move the words before it whenever a swap shows
  // a longer or shorter one. It is padded on its left, so it hugs the gap
  // before the bars.
  const labelCells = ticks === undefined || !labeled ? 0 : Math.min(labelRoom, Math.max(...[ticks.named, ...(hovering ? ticks.prompts.map((_, i) => i).filter(drawnTick) : [])]
    .map(i => cellWidth(name(ticks.prompts, i)))))
  // Each name fills the width, so a card over the named one paints every
  // cell of it: a shorter one would leave the named one's head showing.
  const label = (prompts: Prompt[], i: number) => fitRight(name(prompts, i), labelCells)
  // A line too narrow for any tick, with nothing else to say, draws nothing.
  if (entries.length === 0 && ticks === undefined) return v.drawn
  // One thin line, a blank line above it so it reads apart from the
  // transcript, in two zones: at the left the actions, only the words that
  // need a key now, the keys in the session colour and the rest dim; at the
  // right edge what the session is, dim, then the prompt's name, then the
  // rail, ending in the line's last cell. A spacer that grows
  // takes the line's free cells between them, so the rail stays put as the
  // actions come and go; the row is the line's whole width for it to grow
  // into, and a line with nothing at the right draws no spacer. The context
  // percentage is the bar's to carry; the band does not repeat it. It starts
  // two columns in, where Claude Code draws the bar and the mode line under
  // the prompt. A Button is a block: nested in a Text the engine refuses the
  // whole tree (measured), so each separator stands beside its Button.
  const { actions, status } = zonesOf(entries)
  const right = status.length > 0 || ticks !== undefined
  const drawZone = (zone: FittedEntry[]) => {
    const firstChord = firstChordOf(zone, chords)
    const afterKeys = zone.findLastIndex(entry => entry.kind === 'chord' || entry.key === 'cs-countdown') + 1
    return zone.flatMap((entry, index) => [
      index > 0 && <Text dimColor>{index === afterKeys ? KEYS_END : SEP}</Text>,
      index === firstChord && prefix !== undefined && <Box marginRight={1}><Text bold color="subtle">{prefix}</Text></Box>,
      entry.kind === 'chord' && !entry.keyOnly && key(entry.action),
      entry.kind === 'word'
        ? entry.ink === undefined ? <Text dimColor>{entry.label}</Text>
          : 'lead' in entry.ink ? <Text><Text color={entry.ink.color}>{entry.ink.lead}</Text><Text dimColor>{entry.label.slice(entry.ink.lead.length)}</Text></Text>
          : <Text bold color={entry.ink.color}>{entry.label}</Text>
        : entry.kind === 'chord'
          ? entry.keyOnly ? keyButton(entry) : <Button key={entry.key} action={entry.action} plain label={entry.label} onPress={entry.onPress} />
          : entry.ink === undefined
            ? <Button key={entry.key} plain label={entry.label} onPress={entry.onPress} />
            : 'lead' in entry.ink
              ? <Button key={entry.key} plain label={entry.label} onPress={entry.onPress}><Text color={entry.ink.color}>{entry.ink.lead}</Text>{entry.label.slice(entry.ink.lead.length)}</Button>
              : <Button key={entry.key} plain label={entry.label} onPress={entry.onPress}>{entry.label.slice(0, -entry.ink.tail.length)}<Text color={entry.ink.color}>{entry.ink.tail}</Text></Button>,
    ])
  }
  return (
    <Box flexDirection="column">
      {v.drawn}
      <Box marginTop={1}>
        <Box key="cs-rotate-band" marginLeft={2} {...(right ? { width: v.bodyColumns - 2 } : {})}>
          {drawZone(actions)}
          {right && <Box key="cs-spacer" flexGrow={1} />}
          {right && (
            <Box key="cs-status" marginLeft={actions.length > 0 ? GAP : 0}>
              {drawZone(status)}
              {ticks !== undefined && labeled && (
                <Box width={labelCells} marginLeft={status.length > 0 ? GAP : 0}>
                  {/* the theme's lightest text gray, `subtle`, which follows light and dark: the name stays quieter than the dim words before it */}
                  <Text color="subtle" italic wrap="truncate-end">{label(ticks.prompts, ticks.named)}</Text>
                  {/* a card for each drawn bar but the named one: a prompt folded into `…N` or `M…` has no bar to hover */}
                  {hovering && ticks.prompts.map((_, i) => drawnTick(i) && i !== ticks.named && (
                    <Box position="absolute" top={0} left={0} display="none" hover={{ scope: `cs-rail-${i}`, display: 'flex' }}>
                      <Text color="subtle" italic wrap="truncate-end">{label(ticks.prompts, i)}</Text>
                    </Box>
                  ))}
                </Box>
              )}
              {ticks !== undefined && (
                <Box key="cs-rail" marginLeft={status.length > 0 || labeled ? GAP : 0}>
                  {ticks.from > 0 && <Box marginRight={1}><Text dimColor>{`…${ticks.from}`}</Text></Box>}
                  {ticks.prompts.slice(ticks.from, ticks.to).map((p, j) => {
                    const i = ticks.from + j
                    if (i === ticks.named) return <Text dimColor>{'┃'}</Text>
                    return <Button key={`cs-rail-${i}`} plain dimColor label={ticks.denied.has(p.uuid) ? '┆' : '│'}
                                   hover={hovering ? { scope: `cs-rail-${i}`, dimColor: false } : undefined} onPress={() => ticks.jump(i)} />
                  })}
                  {ticks.to < ticks.prompts.length && <Box marginLeft={1}><Text dimColor>{`${ticks.prompts.length - ticks.to}\u2026`}</Text></Box>}
                </Box>
              )}
            </Box>
          )}
        </Box>
      </Box>
    </Box>
  )
}

// The chord prefix every bound key shares, up to its last space (`ctrl+x` of
// `ctrl+x 1` and `ctrl+x 2`); undefined when none are bound, the bound chords
// differ before their last word, or a bound chord is one word.
export function sharedPrefix(chords: (string | undefined)[]): string | undefined {
  const bound = chords.filter((chord): chord is string => chord !== undefined)
  if (bound.length === 0) return undefined
  const prefixes = bound.map(chord => {
    const at = chord.lastIndexOf(' ')
    return at <= 0 ? undefined : chord.slice(0, at)
  })
  const first = prefixes[0]
  return first !== undefined && prefixes.every(prefix => prefix === first) ? first : undefined
}

// Where each entry draws: on the band above the prompt, or among the keys in
// the footer under it. The band builds one list (buildBandEntries); each site
// draws its own part.
export type Site = 'band' | 'footer'
const SITES = new Map<string, Site>([
  ['cs-rotate', 'footer'], ['cs-countdown', 'footer'], ['cs-wrap', 'footer'], ['cs-filter-chat', 'footer'],
  ['cs-queue', 'band'], ['cs-queued', 'band'], ['cs-features', 'band'], ['cs-gate', 'band'], ['cs-mail', 'band'],
])

// The entries of one site, in the list's order.
export function entriesAt<T extends BandEntry>(entries: T[], site: Site): T[] {
  return entries.filter(entry => {
    const at = SITES.get(entry.key)
    if (at === undefined) throw new Error(`cs: ${entry.key} has no site`)
    return at === site
  })
}

// The status line's record of the line it last printed, under the session
// directory: `<conversation id> <cells> <pid>`, the pid that of the Claude
// Code whose status line it is (_record_width in bin/cs-statusline).
export const STATUS_WIDTH = '.cs/local/statusline-width'
// How often the record is read again while it can move the keys: the status
// line repaints on its own, and a render hook runs again only for its own
// inputs.
export const FOOTER_POLL_MS = 2000

// The cells of the line the status line of Claude Code `pid` last printed
// for conversation `id`, from the record's text; undefined for a record of
// another conversation (an earlier one's), of another Claude Code (the
// conversation is open in a second terminal, of another width), of the two
// at once (`<id> - <pid> <pid>`), or in any other shape.
export function parseStatusWidth(text: string, id: string, pid: string): number | undefined {
  const record = text.match(/^(\S+) (\d{1,4}) (\d+)\n?$/)
  return record !== null && record[1] === id && record[3] === pid ? Number(record[2]) : undefined
}

// The label cs-filter-chat adds to the footer's modes while it is on. KEEP IN
// SYNC with labels.mode in mods/cs-filter-chat/hooks/words.ts (the two mods
// share no module; mods/cs/test pins the two against each other).
export const FILTER_CHAT_MODE = 'filter chat · /filter-chat to switch'

// The cells the footer's mode labels take at the right of the status line's
// row, as the engine joins them. cs-filter-chat adds its label on the way to
// the engine, so this mod's hook sees it or not by the order the two loaded
// in: while the filter chat key draws and reads on, the label is counted
// either way.
export function modesWidth(modes: readonly string[], filterChat: boolean): number {
  return cellWidth((filterChat && !modes.includes(FILTER_CHAT_MODE) ? [...modes, FILTER_CHAT_MODE] : modes).join(' & '))
}

// Between two footer keys; the clear key's countdown follows it after a space.
const FOOTER_SEP = ' · '
const footerGap = (entry: BandEntry) => (entry.key === 'cs-countdown' ? ' ' : FOOTER_SEP)

// The cells the footer's keys take, as drawFooterKeys draws them.
export function keysWidth(keys: BandEntry[]): number {
  return cellWidth(keys.map((entry, index) => `${index > 0 ? footerGap(entry) : ''}${entry.label}`).join(''))
}

// Where the keys draw: at the right end of the notice's row, in the place of
// the notice's hint, or on the band above the prompt. Measured on Claude Code
// 2.1.322:
// - at the notice's right the keys hang a row under the mode labels' site,
//   which the engine draws only in the fullscreen layout: on the main screen
//   it clips them away;
// - there they take no row of their own only while the status line and the
//   mode labels share the row above: the footer pads two cells a side and
//   keeps one between the two, so `columns` must hold the status line's
//   cells, the labels' and STATUS_MARGIN more;
// - there they are painted over the row, so the row must also hold the
//   notice (noticeCells), the keys and NOTICE_GAP, or they cover its end;
// - inline they stand in the hint's place, so only where the hint is the
//   cycle hint and nothing a person reads (isCycleHint), after the notice the
//   engine keeps (the widest without its hint, with the indent and the
//   engine's ` · `), and the row must hold both or it wraps.
// A width nobody recorded leaves the second question open, as does a tree
// another mod draws where the mode labels go, so the keys go inline, which
// asks nothing of the status line's row. Where neither place is safe, or no
// site has said how wide the footer is, they draw on the band.
export type KeysRoute = 'notice-right' | 'inline' | 'band'
export type RouteFacts = { columns: number | undefined; fullscreen: boolean; statusWidth: number | undefined; modesCells: number | undefined; hint: string | undefined; keysCells: number }
const STATUS_MARGIN = 5
const NOTICE_GAP = 3
const INLINE_LEAD = 29
const INLINE_MARGIN = 2
export function keysRoute({ columns, fullscreen, statusWidth, modesCells, hint, keysCells }: RouteFacts): KeysRoute {
  if (columns === undefined) return 'band'
  if (fullscreen && statusWidth !== undefined && modesCells !== undefined && columns >= statusWidth + STATUS_MARGIN + modesCells && columns >= noticeCells(hint) + keysCells + NOTICE_GAP) return 'notice-right'
  return (hint === undefined || isCycleHint(hint)) && columns >= INLINE_LEAD + keysCells + INLINE_MARGIN ? 'inline' : 'band'
}

// The hint the engine draws after the permission notice at rest, alone or,
// for a moment after shift+tab, after the mode's label; a pill (`1 shell`)
// takes its place, and outside those modes the hint is another line.
const CYCLE_HINT = '(shift+tab to cycle)'
const CYCLE_HINT_LABEL = /^[a-z][a-z ]* on $/
export function isCycleHint(hint: string): boolean {
  if (!hint.endsWith(CYCLE_HINT)) return false
  const label = hint.slice(0, -CYCLE_HINT.length)
  return label === '' || CYCLE_HINT_LABEL.test(label)
}

// The cells the notice takes of its row, from the hint the engine last drew
// in it, which names the mode's label only for a moment after shift+tab. The
// widest notice at rest is bypass permissions with the cycle hint: 48 cells,
// assumed for the bare cycle hint and before any hint is seen. A hint that
// carries its label follows the indent and the mode's glyph (NOTICE_INDENT at
// the widest); any other follows a label it does not name, so the widest
// label and the engine's ` · ` are counted before it (NOTICE_LABEL).
const NOTICE_WIDEST = 48
const NOTICE_INDENT = 6
const NOTICE_LABEL = 30
export function noticeCells(hint: string | undefined): number {
  if (hint === undefined || hint === CYCLE_HINT) return NOTICE_WIDEST
  return (isCycleHint(hint) ? NOTICE_INDENT : NOTICE_LABEL) + cellWidth(hint)
}

// The keys that draw under the prompt now: the band's last, less the ones a
// running turn has no use for while the band's last still holds them.
const IDLE_KEYS = new Set(['cs-rotate', 'cs-countdown', 'cs-wrap'])
const liveKeys = () => (turnRunning() ? footer.keys.filter(entry => !IDLE_KEYS.has(entry.key)) : footer.keys)

// What routes the keys now, but for the status line's width.
function routeFacts(keys: BandEntry[]): Omit<RouteFacts, 'statusWidth'> {
  return { columns: screen.columns, fullscreen: screen.fullscreen, modesCells: screen.modes === undefined ? undefined : modesWidth(screen.modes, footer.filterChat), hint: screen.hint, keysCells: keysWidth(keys) }
}

// The one route of the keys under the prompt, for all three sites; undefined
// with no key to draw.
function routeNow(): KeysRoute | undefined {
  const keys = liveKeys()
  return keys.length === 0 ? undefined : keysRoute({ ...routeFacts(keys), statusWidth: footer.statusWidth })
}

// Whether the status line's width can move the keys: not while even a status
// line of no width would leave them off the notice's right.
const statusWidthMatters = (keys: BandEntry[]) => keys.length > 0 && keysRoute({ ...routeFacts(keys), statusWidth: 0 }) === 'notice-right'

// The footer's keys in one row, dim as the hint they stand beside: each key a
// Button that keeps its action, so the chord bound to it still presses it,
// and spells no chord, which the row has no cells for. A Button nested in a
// Text is refused with its whole tree, so each separator stands beside it.
export function drawFooterKeys(keys: BandEntry[], el: BandElements): RenderElement {
  const { Box, Text, Button } = el
  return (
    <Box flexDirection="row">
      {keys.flatMap((entry, index) => [
        index > 0 && <Text dimColor>{footerGap(entry)}</Text>,
        entry.kind === 'word'
          ? <Text bold color={entry.ink !== undefined && 'color' in entry.ink ? entry.ink.color : undefined}>{entry.label}</Text>
          : entry.kind === 'chord'
            ? <Button key={entry.key} action={entry.action} plain dimColor label={entry.label} onPress={entry.onPress} />
            : entry.ink !== undefined && 'tail' in entry.ink
              ? <Button key={entry.key} plain dimColor label={entry.label} onPress={entry.onPress}>{entry.label.slice(0, -entry.ink.tail.length)}<Text color={entry.ink.color}>{entry.ink.tail}</Text></Button>
              : <Button key={entry.key} plain dimColor label={entry.label} onPress={entry.onPress} />,
      ])}
    </Box>
  )
}

// This Claude Code's pid, as its status line knows it: the status line is
// Claude Code's child, and so is a process the mod runs (measured on 2.1.322:
// both name one parent). The engine aborts a process started in a render it
// then supersedes (measured: the first ask at launch), so the pid is asked
// for from a timer, PID_ASKS times a load at most, and the width is read
// again once it is known.
const PID_ASKS = 3
const pidUnknowable = () => ownPid === undefined && !pidAsking && pidAsks >= PID_ASKS
function askClaudePid($: EngineInterface) {
  if (ownPid !== undefined || pidAsking || pidAsks >= PID_ASKS) return
  pidAsking = true
  pidAsks++
  $.clock.after(0, async () => {
    try {
      const said = (await $.process.run(['/bin/sh', '-c', 'echo $PPID'])).stdout.trim()
      if (/^\d+$/.test(said)) ownPid = said
    } catch {
      // no answer: the next read of the width asks again
    }
    pidAsking = false
    if (ownPid !== undefined) await followStatusWidth($)
  })
}

// What this Claude Code's status line last recorded for this conversation;
// undefined when it recorded nothing the mod can read, and until the mod
// knows which Claude Code it runs in.
async function readStatusWidth($: EngineInterface): Promise<number | undefined> {
  if (ownPid === undefined) {
    askClaudePid($)
    return undefined
  }
  try {
    return parseStatusWidth(await $.fs.read(`${await sessionFolder($)}/${STATUS_WIDTH}`), await $.session.id(), ownPid)
  } catch {
    return undefined // no record: this status line is not cs's, or has not drawn yet
  }
}

// What the three sites draw of the keys: where, and which.
const drawnSignature = () => JSON.stringify([routeNow(), liveKeys().map(entry => [entry.key, entry.label, 'ink' in entry ? entry.ink : undefined])])

// One redraw for keys that changed, from a timer: the change is found inside
// a render hook.
function redrawFooter($: EngineInterface) {
  if (footerRedraw) return
  footerRedraw = true
  $.clock.after(0, () => { footerRedraw = false; $.ui.invalidate('ui.render') })
}

// Applies `change` to what the keys are drawn from. The status line's width
// is read when it starts to matter, when the band asks (`reread`: a turn's
// end repaints the status line), and from then on a clock for as long as it
// can move the keys; while it cannot, or the mod has given up asking which
// Claude Code it runs in, it is neither read nor kept. The sites that drew
// from what the change replaced draw again when it moves or changes the keys.
async function changeFooter($: EngineInterface, change: () => void, reread = false) {
  const before = drawnSignature()
  change()
  if (!statusWidthMatters(footer.keys) || pidUnknowable()) {
    footerWatch?.cancel()
    footerWatch = undefined
    if (footer.statusWidth !== undefined) footer = { ...footer, statusWidth: undefined }
  } else if (footerWatch === undefined || reread) {
    footerWatch ??= $.clock.every(FOOTER_POLL_MS, () => followStatusWidth($))
    const statusWidth = await readStatusWidth($)
    footer = { ...footer, statusWidth }
  }
  if (drawnSignature() !== before) redrawFooter($)
}

// The band hands the footer its keys; their presses are taken as they come,
// since a press reads the session afresh.
const postFooter = ($: EngineInterface, keys: BandEntry[], filterChat: boolean) =>
  changeFooter($, () => { footer = { keys, filterChat, statusWidth: footer.statusWidth } }, true)

async function followStatusWidth($: EngineInterface) {
  const statusWidth = await readStatusWidth($)
  await changeFooter($, () => { footer = { ...footer, statusWidth } })
}

const clearFooter = ($: EngineInterface) => changeFooter($, () => { footer = NO_FOOTER })

// What an event says of the screen: its width, and whether the layout is the
// fullscreen one. An event with no viewport says nothing, and leaves what
// another site learned standing.
const viewOf = (viewport: { columns: number; isFullscreen?: boolean } | undefined): Partial<Screen> =>
  viewport === undefined ? {} : { columns: viewport.columns, fullscreen: viewport.isFullscreen === true }

// A site notes what its event says of the screen, and the hint's and the
// band's whether a turn runs.
const noteScreen = ($: EngineInterface, seen: Partial<Screen>, said: Partial<Working> = {}) =>
  changeFooter($, () => { screen = { ...screen, ...seen }; working = { ...working, ...said } })

// One `-features --porcelain` record, as _feature_readiness prints it.
export type FeatureRecord = { task: string; ahead: number; untracked: number; lock: string; state: FeatureState }
type FeatureState = 'ready' | 'merged' | 'staged' | 'untracked' | 'locked' | 'dirty' | 'base-dirty' | 'vault-locked'
// What each state _feature_readiness prints reads as: _feature_state_sentence's
// table (lib/30-worktree.sh), which the test runs against this copy.
const FEATURE_SENTENCES: Record<FeatureState, (record: FeatureRecord) => string> = {
  ready: record => record.ahead === 0 ? 'no commits' : 'ready',
  merged: () => 'merged',
  staged: () => 'retire staged',
  untracked: record => `${record.untracked} ${record.untracked === 1 ? 'file' : 'files'} untracked`,
  locked: record => `${record.lock} session is live`,
  dirty: () => 'uncommitted changes',
  'base-dirty': () => 'base has uncommitted changes',
  'vault-locked': () => 'base vault is locked',
}
const isFeatureState = (state: string): state is FeatureState => Object.hasOwn(FEATURE_SENTENCES, state)

// The records of `-features --porcelain`, or what is wrong with the first line
// that is not one: ten tab-separated fields, a whole `ahead` and `untracked`,
// a known lock and state.
export function parseFeatures(stdout: string): FeatureRecord[] | { unreadable: string } {
  const records: FeatureRecord[] = []
  for (const line of stdout.split('\n')) {
    if (line === '') continue
    const fields = line.split('\t')
    const [task, , ahead, , , , untracked, , lock, state] = fields
    if (fields.length !== 10 || task === undefined || task === '' || !/^\d+$/.test(ahead ?? '') || !/^\d+$/.test(untracked ?? '') || lock === undefined || !/^(none|base|worktree)$/.test(lock) || state === undefined || !isFeatureState(state)) return { unreadable: line }
    records.push({ task, ahead: Number(ahead), untracked: Number(untracked), lock, state })
  }
  return records
}

function stateWord(record: FeatureRecord): string {
  return FEATURE_SENTENCES[record.state](record)
}

// The word for a base's records.
export function featuresWordOf(records: FeatureRecord[]): FeaturesWord | undefined {
  if (records.length === 0) return undefined
  const count = `${records.length} ${records.length === 1 ? 'feature' : 'features'}`
  const ready = records.filter(r => stateWord(r) === 'ready')
  const only = ready[0]
  if (ready.length === 1 && only !== undefined) return { label: `${count} \u00b7 ${cutTask(only.task)} ready`, finish: only.task }
  if (ready.length > 1) return { label: `${count} \u00b7 ${ready.length} ready`, finish: '' }
  const one = records[0]
  if (records.length === 1 && one !== undefined) return { label: `${count} \u00b7 ${cutTask(one.task)} ${stateWord(one)}` }
  return { label: `${count} \u00b7 none ready` }
}

// The hooks do not wait on cs: a base's readiness walks git for every
// feature (1.4 s measured for one), so the band redraws when it answers.
function readFeaturesLater($: EngineInterface) {
  refreshFeatures($).catch(err => $.ui.log(LOGS.featuresUnread(String(err instanceof Error ? err.message : err))))
}

// Asks cs for the session's features and redraws the band when the word
// moved. Only the lead conversation of a base session asks (cs never admits
// `@` in a name it creates, so `@` marks a feature); a reading still running
// is not doubled.
async function refreshFeatures($: EngineInterface) {
  if (featuresReading) return
  featuresReading = true
  try {
    const word = await readFeatures($)
    if (word?.label !== featuresWord?.label || word?.finish !== featuresWord?.finish) {
      featuresWord = word
      $.ui.invalidate('ui.render')
    }
  } finally {
    featuresReading = false
  }
}

async function readFeatures($: EngineInterface): Promise<FeaturesWord | undefined> {
  const bin = await $.env.get("CS_BIN")
  if (!bin || !(await ownsRotation($))) return undefined
  const base = await csSessionName($, await sessionFolder($))
  // A feature (`base@task`) draws no word: /finish lands it from its base,
  // and asked from here cs reads the base conversation's own lock as `locked`.
  if (base === undefined || base.includes('@')) return undefined
  // A base with no `<base>@<task>` directory beside it has no features: cs is
  // not asked, and no clock asks again. /feature runs in the base's own
  // conversation, so the turn it ends in reads the new feature.
  if (!(await hasFeatureDirs($, base))) return undefined
  featuresClock ??= $.clock.every(FEATURES_POLL_MS, () => { if (bandIdle) return refreshFeatures($) })
  let complaint: string | undefined
  let word: FeaturesWord | undefined
  try {
    const result = await $.process.run([bin, base, '-features', '--porcelain'], { timeoutMs: FEATURES_TIMEOUT_MS })
    const parsed = result.exitCode === 0 ? parseFeatures(result.stdout) : undefined
    if (parsed === undefined) {
      complaint = LOGS.featuresExited(base, result.exitCode, result.stderr.split('\n').filter(l => l.trim() !== '').slice(-1)[0] ?? '')
    } else if ('unreadable' in parsed) {
      complaint = LOGS.featuresUnreadable(base, parsed.unreadable)
    } else {
      word = featuresWordOf(parsed)
    }
  } catch (err) {
    complaint = LOGS.featuresNoAnswer(base, String(err instanceof Error ? err.message : err))
    // A reading that did not answer in its budget would not answer in the
    // next one either (a large checkout, a slow disk): the clock stops, and
    // the next turn's end asks once more.
    featuresClock?.cancel()
    featuresClock = undefined
  }
  if (complaint !== undefined && complaint !== featuresComplaint) $.ui.log(complaint)
  featuresComplaint = complaint
  return word
}

// The hooks that paint do not wait on a cs fork for its settings: the answer
// lands in fileSettings, and the band redraws when a value moved.
function readSettingsLater($: EngineInterface) {
  void readSettings($)
}

// One read at a time: a caller that needs the answer waits on the read in
// flight rather than starting a second.
function readSettings($: EngineInterface): Promise<void> {
  if (settingsInFlight === undefined) settingsInFlight = refreshFileSettings($).finally(() => { settingsInFlight = undefined })
  return settingsInFlight
}

// Asks cs for its settings, by the path the launch exported; the child
// inherits claude's environment, so cs judges the same pins this process has.
// A failed or unreadable answer keeps the settings last read and is logged
// once until the complaint changes; a read still running is not doubled.
async function refreshFileSettings($: EngineInterface) {
  let complaint: string | undefined
  try {
    const bin = await $.env.get("CS_BIN")
    if (!bin) return
    const result = await $.process.run([bin, '-config', 'list', '--porcelain'], { timeoutMs: SETTINGS_TIMEOUT_MS })
    const read = result.exitCode === 0 ? fileSettingsFrom(result.stdout) : undefined
    if (read === undefined) {
      complaint = LOGS.settingsExited(result.exitCode, result.stderr.split('\n').filter(l => l.trim() !== '').slice(-1)[0] ?? '')
    } else if ('unreadable' in read) {
      complaint = LOGS.settingsUnreadable(read.unreadable)
    } else if (!sameSettings(read, fileSettings)) {
      fileSettings = read
      $.ui.invalidate('ui.render')
    }
  } catch (err) {
    complaint = LOGS.settingsUnread(String(err instanceof Error ? err.message : err))
  }
  if (complaint !== undefined && complaint !== settingsComplaint) $.ui.log(complaint)
  settingsComplaint = complaint
}

function sameSettings(a: Map<string, FileSetting>, b: Map<string, FileSetting>): boolean {
  return a.size === b.size && [...a].every(([key, s]) => b.get(key)?.value === s.value && b.get(key)?.source === s.source)
}

// A value a settings file gave (source session or machine); any other source
// leaves the environment's value to its reader.
function fileValue(key: string): string | undefined {
  return fileValueOf(fileSettings, key)
}

// The theme and the background a reader draws with. The background follows
// its own record: a file's value, the environment's for a shell pin or the
// launch's measurement, and none when cs reports it as default, as the
// environment may still hold a measurement cs dropped for a file theme of
// the other polarity. Before cs has answered, the environment's.
async function themeAndBackground($: EngineInterface): Promise<{ theme: string | undefined; bg: string | undefined }> {
  const bg = fileSettings.get('CS_TERM_BG_RGB')
  return {
    theme: fileValue('CS_TERM_THEME') ?? await $.env.get("CS_TERM_THEME"),
    bg: bg === undefined ? await $.env.get("CS_TERM_BG_RGB")
      : bg.source === 'session' || bg.source === 'machine' ? bg.value
      : bg.source === 'default' ? undefined
      : await $.env.get("CS_TERM_BG_RGB"),
  }
}

// Whether the sessions root holds a feature of `base`: cs names each one's
// directory `<base>@<task>` there.
async function hasFeatureDirs($: EngineInterface, base: string): Promise<boolean> {
  const root = await sessionsRoot($)
  if (root === undefined) return false
  let entries: { name: string }[]
  try {
    entries = await $.fs.list(root)
  } catch {
    return false // no sessions root to list: no features
  }
  return entries.some(entry => entry.name.startsWith(`${base}@`))
}

// The prompts the rail draws a bar for, `from` up to but not including
// `to`: those before fold into its `…N` run, those after into its `M…` run.
type RailWindow = { from: number; to: number }

// The bars the rail draws of `count` prompts: the most, up to `most`, that
// fit `budget` cells with their runs, and always the named one. They end at
// the newest prompt, slid back only as far as the named one, where it is the
// first; undefined when not even the named bar fits.
export function railTicks(count: number, budget: number, most: number, named: number): RailWindow | undefined {
  if (!Number.isInteger(named) || named < 0 || named >= count) throw new Error(`cs: the rail named prompt ${named} of ${count}`)
  for (let drawn = Math.min(most, count); drawn >= 1; drawn--) {
    const from = Math.min(count - drawn, named)
    const shown = { from, to: from + drawn }
    if (railCells(count, shown) <= budget) return shown
  }
  return undefined
}

// The rail's least: the named bar alone.
function leastWindow(named: number): RailWindow {
  return { from: named, to: named + 1 }
}

// The cells the rail takes: its bars, and each run with the space between it
// and the bars.
function railCells(count: number, { from, to }: RailWindow): number {
  return foldCells(from) + to - from + foldCells(count - to)
}

// The cells of a run of folded prompts, `…N ` before the bars or ` N…`
// after them, the space included; none when no prompt folds.
function foldCells(folded: number): number {
  return folded > 0 ? `\u2026${folded}`.length + 1 : 0
}

// The prompt the band names: the newest, or the one being read (CS_BAND_PROMPT).
function namedIndex(): number {
  return bandOptions?.prompt === 'read' ? readIndex() : prompts.length - 1
}

// The prompt being read: of the prompts whose drawn row has reported what of
// it is on screen, the one drawn highest (the row cut at the viewport's top
// reports the rows scrolled away as `first`; every other visible row reports
// 0, and of those the earliest prompt is the higher); when none has reported,
// the prompt last read (the reader is inside a reply, its prompt scrolled
// away), else the newest.
function readIndex(): number {
  let best = -1
  let bestFirst = -1
  prompts.forEach((p, i) => {
    const id = requestIdOf(p)
    const report = id === undefined ? undefined : shown.get(id)
    if (report !== undefined && report.first > bestFirst) { best = i; bestFirst = report.first }
  })
  if (best >= 0) return best
  return drawnRead >= 0 && drawnRead < prompts.length ? drawnRead : prompts.length - 1
}

// The id the engine drew a prompt's row under: by the row's uuid (the engine
// keys a message row by its message id; a message split into rows keeps the
// uuid's first four groups), else by the first line's text when no other
// prompt carries it, as a row drawn before the transcript stored it is
// matched (a repeated "continue" would bind every one to the same row);
// undefined while no row has.
function requestIdOf(p: Prompt): string | undefined {
  const byKey = drawnRows.get(rowKey(p.uuid))
  if (byKey !== undefined) return byKey.requestId
  if (prompts.filter(q => q.text === p.text).length > 1) return undefined
  for (const drawn of drawnRows.values()) if (drawn.text === p.text) return drawn.requestId
  return undefined
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const rowKey = (id: string) => (UUID.test(id) ? id.slice(0, 24) : id)

// A prompt's text as the rail carries it: the first non-blank line, trimmed,
// cut to RAIL_TEXT_CHARS with an ellipsis.
// Terminal cells, not UTF-16 length: wide CJK and emoji take two, combining
// marks none, and a cut keeps whole graphemes. The same measure as
// mods/cs-mermaid/hooks/text.ts, for the band's named gap.
const WIDE = /[\u1100-\u115f\u2e80-\u303e\u3041-\u33ff\u3400-\u4dbf\u4e00-\u9fff\ua000-\ua4cf\uac00-\ud7a3\uf900-\ufaff\ufe30-\ufe4f\uff00-\uff60\uffe0-\uffe6]|[\u{1F300}-\u{1F64F}]|[\u{1F900}-\u{1F9FF}]|[\u{20000}-\u{3FFFD}]/u
const ZERO = /^[\p{M}\u200b-\u200f\ufe0f]+$/u

function graphemes(text: string): string[] {
  const Segmenter = (Intl as { Segmenter?: new (locale: string, options: { granularity: 'grapheme' }) => { segment(input: string): Iterable<{ segment: string }> } }).Segmenter
  if (!Segmenter) return Array.from(text)
  return Array.from(new Segmenter('en', { granularity: 'grapheme' }).segment(text), piece => piece.segment)
}

function cellsOf(grapheme: string): number {
  if (ZERO.test(grapheme)) return 0
  return WIDE.test(grapheme.replace(/[\p{M}\u200b-\u200f\ufe0f]/gu, '')) ? 2 : 1
}

function cellWidth(text: string): number {
  return graphemes(text).reduce((sum, grapheme) => sum + cellsOf(grapheme), 0)
}

// `text` at most `width` cells wide, ending in `…` when anything was cut; a
// cut that lands after a space drops the space, so the `…` sits on the word.
// A label cut to `cells`, or to its glyph where the cut would land inside the
// queue press's count: `▤ run 1…` of twelve tasks names another number.
function shortened(label: string, cells: number): string {
  const cut = cutToCells(label, cells)
  const count = QUEUE_COUNT.exec(label)?.[0]
  return count !== undefined && cellWidth(cut) <= cellWidth(count) ? cutToCells(label, SHORTEST_CELLS) : cut
}

function cutToCells(text: string, width: number): string {
  if (cellWidth(text) <= width) return text
  let fitted = ''
  let used = 0
  for (const grapheme of graphemes(text)) {
    const cells = cellsOf(grapheme)
    if (used + cells > width - 1) break
    fitted += grapheme
    used += cells
  }
  return `${fitted.trimEnd()}\u2026`
}

// `text` cut to `width` cells, with spaces before it to fill `width`.
function fitRight(text: string, width: number): string {
  const fitted = cutToCells(text, width)
  return ' '.repeat(Math.max(0, width - cellWidth(fitted))) + fitted
}

// The typeahead rows for the word at the cursor (`token`, starting at
// `start` in the draft `text`) when it is the first argument of /cs: the
// rail words it starts, then the newest PROMPT_ROWS prompts whose number it
// starts or whose whole first line holds it, whatever the case, each shown
// by its rail text. None for any other draft, or while the rail has no
// prompts.
export function promptRows(list: Prompt[], text: string, start: number, token: string): { text: string; label: string; description: string }[] {
  if (list.length === 0 || !/^\/cs\s+$/.test(text.slice(0, start))) return []
  const typed = token.toLowerCase()
  const words = RAIL_WORDS.filter(w => w.word.startsWith(typed)).map(w => ({ text: w.word, label: w.word, description: w.goes }))
  const matches = list.map((p, i) => ({ number: String(i + 1), prompt: p }))
    .filter(m => m.number.startsWith(typed) || m.prompt.line.toLowerCase().includes(typed))
    .reverse().slice(0, PROMPT_ROWS)
    .map(m => ({ text: m.number, label: m.number, description: m.prompt.text }))
  return [...words, ...matches]
}

// The first non-blank line of `text`, trimmed.
function wholeFirstLine(text: string): string {
  return text.split('\n').map(l => l.trim()).find(l => l !== '') ?? ''
}

function firstLine(text: string): string {
  const line = wholeFirstLine(text)
  const pieces = graphemes(line)
  return pieces.length > RAIL_TEXT_CHARS ? `${pieces.slice(0, RAIL_TEXT_CHARS - 1).join('')}\u2026` : line
}

// Scrolls the transcript to prompt `i`'s row, from a press or a typed /cs,
// which is when the engine lets a plugin move a transcript row. A refusal
// marks the tick dotted and is toasted once a session; a prompt no row has
// drawn since a resume is tried by its uuid, and a refusal for want of a
// drawn row says so once instead.
async function jumpTo($: EngineInterface, i: number) {
  const p = prompts[i]
  if (p === undefined) return
  const id = requestIdOf(p)
  const result = await $.ui.scroll({ to: { requestId: id ?? p.uuid }, block: 'start' })
  if (result.deny === undefined) {
    if (denied.delete(p.uuid)) $.ui.invalidate('ui.render')
    return
  }
  if (id === undefined && /nothing drawn/.test(result.deny)) {
    if (!notYetSaid) { notYetSaid = true; $.ui.toast(TOASTS.promptNotDrawn) }
    return
  }
  if (!denied.has(p.uuid)) { denied.add(p.uuid); $.ui.invalidate('ui.render') }
  if (!denySaid) { denySaid = true; $.ui.toast(TOASTS.scrollRefused(result.deny)) }
}

// Reads the transcript again when it moved and redraws the band when the
// prompts changed. A file that cannot be read (none yet, or cs is not the
// launcher) lists nothing.
async function refreshRail($: EngineInterface) {
  const path = await transcriptPath($)
  let size: number
  let mtimeMs: number
  try {
    ({ size, mtimeMs } = await $.fs.stat(path))
  } catch {
    if (prompts.length > 0) { prompts = []; $.ui.invalidate('ui.render') }
    railFile = undefined
    return
  }
  if (railFile !== undefined && railFile.path === path && railFile.size === size && railFile.mtimeMs === mtimeMs) return
  let text: string
  try {
    if (size > READ_CAP) {
      // Past what one read may copy, the newest READ_CAP bytes; the cut's
      // partial first line is dropped by the parser.
      text = (await $.process.run(['tail', '-c', String(READ_CAP), path])).stdout
      if (!tailSaid) { tailSaid = true; $.ui.toast(TOASTS.transcriptTail()) }
    } else {
      text = await $.fs.read(path)
    }
  } catch (err) {
    $.ui.log(LOGS.transcriptUnread(String(err instanceof Error ? err.message : err)))
    return
  }
  railFile = { path, size, mtimeMs }
  const next = parsePrompts(text)
  const changed = next.length !== prompts.length || next.some((p, i) => p.uuid !== prompts[i].uuid || p.text !== prompts[i].text)
  prompts = next
  if (changed) $.ui.invalidate('ui.render')
}

// Where Claude Code writes this conversation's transcript: the session's own
// config dir's projects/ when it has one (.cs/claude-config, an encrypted
// session; a link a locked vault left dangling still names it, so $.fs.stat,
// which answers such a link, asks rather than $.fs.exists, which follows it),
// else CS_TRANSCRIPTS_DIR, else CLAUDE_CONFIG_DIR's projects/, else
// ~/.claude/projects. Under that, the folder Claude Code started in (the
// session's, under cs: the file stays there when a shell command moves the
// cwd) as resolved with every character outside [A-Za-z0-9] made `-`, then
// <session id>.jsonl. cs's own
// _claude_project_dir (lib/02-shared.sh) reads a CLAUDE_CONFIG_DIR naming some
// session's .cs/claude-config as inherited and looks in the shell's config dir
// instead, because a launch decides there for the claude it is about to start,
// which runs on the shell's config. The mod runs inside the claude that writes
// the transcript, and Claude Code writes it under that process's own
// CLAUDE_CONFIG_DIR, whatever the dir is named.
async function transcriptPath($: EngineInterface): Promise<string> {
  const cwd = await sessionFolder($)
  const config = await $.env.get("CLAUDE_CONFIG_DIR")
  let base = (await $.env.get("CS_TRANSCRIPTS_DIR")) || `${config || `${await $.env.get("HOME")}/.claude`}/projects`
  const own = `${cwd}/.cs/claude-config`
  if (await $.fs.stat(own).then(() => true, () => false)) base = `${own}/projects`
  const resolved = (await resolvedPath($, cwd)) ?? cwd
  return `${base}/${resolved.replace(/[^A-Za-z0-9]/g, '-')}/${await $.session.id()}.jsonl`
}

// The person's prompts on the live branch of a transcript's JSONL, in order.
// The live branch is the chain of parents from the last row (a /rewind leaves
// its abandoned rows in the file off that chain; a /compact boundary row
// links on through logicalParentUuid). A prompt is a user row the person
// sent: not a tool result, a slash command's echo, a meta row (hook feedback,
// an image), a compact summary, a sidechain's, one the engine stamped another
// origin, an interrupt the engine wrote for the person, or one framed by a
// tag alone on its first line (a teammate's message, a command's output). A
// line that is not a row (torn, or not JSON) is skipped.
const FRAMED = /^<[A-Za-z][\w:-]*(\s[^>]*)?>(<\/[\w:-]+>)?$|^<[A-Za-z][\w:-]*>[^<]*<\/[\w:-]+>$/
const INTERRUPT = /^\[Request interrupted by user/
export function parsePrompts(jsonl: string): Prompt[] {
  const rows: any[] = []
  for (const line of jsonl.split('\n')) {
    if (line.trim() === '') continue
    try {
      const row = JSON.parse(line)
      if (typeof row?.uuid === 'string') rows.push(row)
    } catch {
      // a torn last line while the engine appends, or not a row
    }
  }
  const byId = new Map(rows.map(row => [row.uuid, row]))
  const live = new Set<string>()
  let row = [...rows].reverse().find(r => !r.isSidechain)
  while (row !== undefined && !live.has(row.uuid)) {
    live.add(row.uuid)
    const parent = row.parentUuid ?? row.logicalParentUuid
    row = typeof parent === 'string' ? byId.get(parent) : undefined
  }
  const out: Prompt[] = []
  for (const r of rows) {
    if (!live.has(r.uuid) || r.type !== 'user' || r.isMeta || r.isCompactSummary || r.isSidechain) continue
    if (r.origin?.kind !== undefined && r.origin.kind !== 'human') continue
    const content = r.message?.content
    let text: string | undefined
    if (typeof content === 'string') text = content
    else if (Array.isArray(content)) {
      if (content.some((b: any) => b?.type === 'tool_result')) continue
      text = content.filter((b: any) => b?.type === 'text' && typeof b.text === 'string').map((b: any) => b.text).join('\n')
    }
    if (text === undefined) continue
    const line = firstLine(text)
    if (line === '' || FRAMED.test(line) || INTERRUPT.test(line)) continue
    out.push({ uuid: r.uuid, text: line, line: wholeFirstLine(text) })
  }
  return out
}

// Only the first line belongs to the verdict. The next one holds samples.
async function contextMarks($: EngineInterface, cwd: string, id: string) {
  const path = `${cwd}/.cs/local/context-marks`
  try {
    if (!id || !(await $.fs.exists(path))) return
    const fields = (await $.fs.read(path)).split('\n', 1)[0].trim().split(/\s+/)
    const [verdict, tokens, , , forced, , sid] = fields
    if (fields.length !== 7 || sid !== id || !/^\d+$/.test(tokens)) return
    if (!['ok', 'heads-up', 'rotate', 'forced', 'off'].includes(verdict)) return
    return { verdict, forced }
  } catch {
    // The writer can replace the file between the existence check and read.
    return undefined
  }
}

async function rotateDue($: EngineInterface, id: string): Promise<boolean> {
  if ((fileValue('CS_ROTATE_DISABLE') ?? await $.env.get("CS_ROTATE_DISABLE")) === '1') return false
  const marks = await contextMarks($, await sessionFolder($), id)
  if (marks) return marks.verdict === 'rotate' || marks.verdict === 'forced'
  const { percent } = (await $.session.usage()).context
  return percent !== undefined && percent >= DEFAULT_PERCENT
}

// A conversation id the mod has not met yet is the current one from here on,
// and the call says so. It is a birth, to be judged by its first turn's end,
// only when a /clear was seen since the last id; a /resume, a launch or a
// reload adopt unjudged, and an earlier judgment of the same id is dropped
// with them.
async function noteConversation($: EngineInterface, id: string): Promise<boolean> {
  if (id === adopted) return false
  const reapplyColor = adopted !== undefined || clearSeen
  adopted = id
  startPercent = undefined
  bornForced = false
  birth = clearSeen ? id : undefined
  clearSeen = false
  if (reapplyColor && (await isCsSession($, await sessionFolder($)))) {
    const color = await sessionColor($)
    if (color !== undefined && Object.hasOwn(SESSION_PALETTE, color)) {
      $.command.run({ command: 'color', args: color }).catch(err => {
        $.ui.log(LOGS.colorFailed(color, String(err).replace(/[\r\n]+/g, ' ')))
      })
    }
  }
  return true
}

// Runs /rotate for the person once a turn ends past the force threshold, once
// per conversation, from a timer: the contract refuses `$.command.run` inside
// a hook the turn is waiting on, and a `clock.after` callback runs once the
// hook has returned (measured: a 0 ms timer scheduled in turn.complete ran the
// command). A rejected run is not retried; the button stays for the person.
// While a queue runs its tasks the /rotate is the Stop hook's to ask for, and
// only the countdown on an armed handoff runs from here. A way out that finds
// no handoff armed, or never looks, goes to `missed`, which records it if one
// was armed as the turn ended. The ways out that find one record themselves.
async function forceRotation($: EngineInterface, reason: string, missed: (record: ClearRecord) => void) {
  if ((fileValue('CS_ROTATE_DISABLE') ?? await $.env.get("CS_ROTATE_DISABLE")) === '1') return missed(CLEARS.disabled)
  if (!(await ownsRotation($))) return missed(CLEARS.notLead)
  const id = await $.session.id()
  const cwd = await sessionFolder($)
  const marks = await contextMarks($, cwd, id)
  const percent = marks ? undefined : (await $.session.usage()).context.percent
  await noteConversation($, id)
  if (birth === id) {
    birth = undefined
    startPercent = percent
    bornForced = marks?.verdict === 'forced'
    if (bornForced && marks) {
      $.ui.toast(TOASTS.forcedAtBirth(marks.forced))
    } else if (startPercent !== undefined && startPercent >= FORCE_DEFAULT) {
      bornForced = true
      $.ui.toast(TOASTS.forceBelowStart(FORCE_DEFAULT, startPercent))
    }
  }
  // A turn that ended without an answer (aborted, say) still judges the
  // birth above, so a conversation that grew by working is never taken for
  // one born past the mark; it rotates nothing.
  if (reason !== 'answer') return missed(CLEARS.unanswered(reason))
  if (await handoffArmed($)) {
    if (ticker) recordClear($, CLEARS.counting)
    else if (await sessionVetted($, cwd)) startCountdown($)
    else recordClear($, CLEARS.refused(refusalNow()))
    return
  }
  missed(CLEARS.disarmed)
  if (bornForced) return
  if (marks) {
    if (marks.verdict !== 'forced') return
  } else {
    if (percent === undefined || percent < FORCE_DEFAULT) return
    if (startPercent !== undefined && startPercent >= FORCE_DEFAULT) return
  }
  // A queue that runs its tasks rotates through cs's Stop hook, between two
  // of them: a /rotate from here would take a turn the hook counts as a
  // task's. The hook drains only a queue that holds a task, so a state left
  // at draining over an empty queue stops nothing here.
  if ((await queueLength($)) > 0 && (await queueRunning($))) return
  if (!(await sessionVetted($, cwd))) return
  const forced = `${cwd}/${FORCED}`
  if ((await $.fs.exists(forced)) && (await $.fs.read(forced)).trim() === id) return
  await $.fs.write(forced, `${id}\n`)
  $.clock.after(0, () => {
    rotate($).catch(err => $.ui.toast(TOASTS.rotateFailed(String(err))))
  })
}

// Counts the band down, one redraw a second (the contract folds calls past
// ten a second). Each redraw re-reads the marker and the handoff: the count
// must see the press and the prompt that stop it, so nothing here is cached.
// At zero the /clear runs if the handoff is still armed, this is the lead, cs
// trusts the session, and nothing waits on the person once those reads are
// done: no turn (a Stop hook's turn starts with no prompt to stop the count),
// no question dialog, no survey, and the band or the hint under the prompt
// raised since the tick before. Otherwise the count stops, a toast says why,
// and the button stays where the band is drawn. A band not raised under a
// hint that is (another mod has the band) stops nothing: the /clear runs, and
// a toast then says the count reached zero unseen.
function startCountdown($: EngineInterface) {
  left = GRACE_SECONDS
  bandSurvey = false
  // From a timer: the count starts inside the turn's own hook.
  $.clock.after(0, () => toastNextStep($))
  ticker = $.clock.every(1000, async () => {
    // Nothing to count once stopped, and nothing below zero: a period that
    // lands while the zero tick is still reading leaves the count where it is.
    if (left === undefined || left <= 0) return
    left -= 1
    const stale = !bandDrawn
    if (left > 0) { bandDrawn = false; hintDrawn = false; dialogDrawn = false }
    $.ui.invalidate('ui.render')
    // The keys under the prompt are what the band last put there, the count's
    // seconds among them: a band not raised since the last tick vouches for
    // none of them, and puts them back when it is raised again.
    try {
      if (stale) await clearFooter($)
      if (left > 0) return
      await countZero($)
    } catch (err) {
      // A read that throws at zero would leave the count there for good.
      if (left !== 0) throw err
      stopCountdown($)
      $.ui.toast(TOASTS.clearFailed(String(err)))
      recordClear($, CLEARS.zeroRefused(TOASTS.clearFailed(String(err)), zeroFlags()))
    }
  })
  recordClear($, CLEARS.started)
}

// The count holds at zero through the reads below: a prompt or a press
// landing meanwhile stops it (left becomes undefined), and this tick then
// does nothing, so nothing clears twice or behind a new turn.
async function countZero($: EngineInterface) {
  // What waits on the person already spares the reads, a cs process among
  // them; it is read again once they are done.
  const waiting = waitsOnPerson()
  const armed = waiting === undefined && (await handoffArmed($))
  const lead = armed && (await ownsRotation($))
  const told = lastRefusal
  const vetted = lead && (await sessionVetted($, await sessionFolder($)))
  if (left !== 0) return
  stopCountdown($)
  // Read after the reads: a redraw late by a tick can raise the band during
  // them. What kept a band from being raised is not known here.
  const unseen = !bandDrawn
  const refusal = waiting ?? (!armed ? TOASTS.countDisarmed : !lead ? TOASTS.countNotLead : waitsOnPerson() ?? (unseen && !hintDrawn ? TOASTS.countHidden : undefined))
  if (refusal !== undefined) {
    $.ui.toast(refusal)
    // Nothing is awaited since the state behind the refusal was last read, so
    // these are the flags it was judged on.
    return recordClear($, CLEARS.zeroRefused(refusal, zeroFlags()))
  }
  if (!vetted) {
    // The vet toasts a refusal it has not said before; this zero says its
    // own either way.
    if (lastRefusal !== undefined && lastRefusal === told) $.ui.toast(TOASTS.noRotation(lastRefusal))
    return recordClear($, CLEARS.zeroRefused(TOASTS.noRotation(refusalNow()), zeroFlags()))
  }
  // Said once the /clear has run: a toast shown before it leaves the screen
  // with the conversation (measured).
  try {
    await clearAndContinue($)
  } catch (err) {
    return $.ui.toast(TOASTS.clearFailed(String(err)))
  }
  if (unseen) $.ui.toast(TOASTS.clearUnseen)
}

// What waits on the person as the count reaches zero, as the toast that says
// the /clear did not run; undefined when nothing does. What the band last
// said of a turn counts only while the band is still drawn: a typed command
// draws it as working for a moment (measured), and a band taken just then
// would say so for good. The hint's word and the main loop's turn events
// stand either way.
function waitsOnPerson(): string | undefined {
  if (working.turn || working.hint || (bandDrawn && working.band)) return TOASTS.midTurn('/clear')
  if (dialogDrawn) return TOASTS.countQuestion
  if (bandSurvey) return bandDrawn ? TOASTS.countSurvey : TOASTS.countSurveyUnseen
  return undefined
}

function zeroFlags(): ZeroFlags {
  return { turn: working.turn, hint: working.hint, band: working.band, bandDrawn, hintDrawn, dialogDrawn, survey: bandSurvey }
}

function stopCountdown($: EngineInterface) {
  ticker?.cancel()
  ticker = undefined
  left = undefined
  $.ui.invalidate('ui.render')
}

// Records that a main-loop turn ended with a handoff armed, and says whether
// one was. It never rejects, and nothing but a record waits on it: the read of
// the marker may not come back.
async function recordTurnEnd($: EngineInterface, reason: string): Promise<boolean> {
  try {
    if (!(await handoffArmed($))) return false
  } catch (err) {
    sayUnrecorded($, String(err instanceof Error ? err.message : err))
    return false
  }
  recordClear($, CLEARS.turnEnded(reason))
  return true
}

// Records a way out of a turn's end that starts no count, where a handoff was
// armed as the turn ended.
function recordNoCount($: EngineInterface, armed: Promise<boolean>, record: ClearRecord) {
  void armed.then(was => { if (was) recordClear($, record) })
}

// A load runs no count, and the engine cancelled the one a reload found
// running. Only the lead runs one, so no other conversation's load says so.
async function recordLoad($: EngineInterface) {
  try {
    if ((await handoffArmed($)) && (await ownsRotation($))) recordClear($, CLEARS.loaded)
  } catch (err) {
    sayUnrecorded($, String(err instanceof Error ? err.message : err))
  }
}

// Keeps one record of the automatic /clear: a missed one as a transcript row,
// each as a line of the session log. Returns at once, the line stamped and its
// append left to run, so no count and no /clear ever waits on it.
function recordClear($: EngineInterface, { line, row }: ClearRecord) {
  if (row !== undefined) $.ui.log(row)
  const entry = `[${logStamp(new Date())}] Auto-clear: ${line.replace(/\s*[\r\n]+\s*/g, ' ')}\n`
  recording = recording.then(() => appendToSessionLog($, entry))
}

// Local time, as the autosave hook stamps its lines in the same log.
function logStamp(at: Date): string {
  const two = (n: number) => String(n).padStart(2, '0')
  return `${at.getFullYear()}-${two(at.getMonth() + 1)}-${two(at.getDate())} ${two(at.getHours())}:${two(at.getMinutes())}:${two(at.getSeconds())}`
}

// Appends its stdin to the session log of the directory $1, by the library
// the hooks write that log with. A log behind a locked vault, or in a session
// whose control files git tracks, takes no line, as from a hook; one that is
// a link out of the session is refused with the link's name.
const APPEND_TO_SESSION_LOG = [
  '. "${CS_HOOKS_DIR:-$HOME/.claude/hooks/cs}/cs-shared.sh" || exit 1',
  'dir=$(cs_private_dir "$1/.cs") || exit 0',
  '! cs_files_tracked_notice "$1/.cs" "$1" > /dev/null || exit 0',
  'cs_append_inside "$dir/session.log" cat',
].join('\n')

// Writes only in a cs session that .cs/local/disabled does not opt out: a
// cloned repository can carry an armed handoff of its own.
async function appendToSessionLog($: EngineInterface, entry: string) {
  let failure: string | undefined
  try {
    const cwd = await sessionFolder($)
    if ((await $.fs.exists(`${cwd}/.cs/local/disabled`)) || !(await isCsSession($, cwd))) return
    const result = await $.process.run(['bash', '-c', APPEND_TO_SESSION_LOG, 'bash', cwd], { stdin: entry, timeoutMs: RECORD_TIMEOUT_MS })
    if (result.exitCode !== 0) failure = result.stderr.split('\n').filter(l => l.trim() !== '').slice(-1)[0] ?? LOGS.appendExited(result.exitCode)
  } catch (err) {
    failure = String(err instanceof Error ? err.message : err)
  }
  if (failure !== undefined) sayUnrecorded($, failure)
}

// A record that could not be made is said once a load.
function sayUnrecorded($: EngineInterface, failure: string) {
  if (recordFailureSaid) return
  recordFailureSaid = true
  $.ui.log(LOGS.clearUnrecorded(failure))
}

// Toasts the armed handoff's next step for the count that scheduled it, if
// that count still runs and the handoff has not been toasted: what the next
// conversation will do, read while the count runs. A handoff with no next step
// toasts nothing.
async function toastNextStep($: EngineInterface) {
  if (ticker === undefined) return
  const text = await armedHandoff($)
  if (text === undefined || text === stepToastedFor || ticker === undefined) return
  stepToastedFor = text
  const line = nextStepLine(text)
  if (line !== undefined) $.ui.toast(TOASTS.nextStep(line))
}

// How much of the next step the toast carries: one line, cut past this.
export const NEXT_STEP_CHARS = 160

// The first line of the handoff's Next Step section (`# Next Step`, `## 1.
// Next Step`), trimmed, cut to NEXT_STEP_CHARS with an ellipsis; undefined
// when the handoff has no such section or the section is empty. A `#` line
// inside a fenced block (a shell comment in a command block) is the step's
// text, not the next section, and a line that opens or closes a fence is not
// the step's first line.
export function nextStepLine(text: string): string | undefined {
  const lines = text.split('\n')
  const start = lines.findIndex(line => /^#+\s*(\d+\.\s*)?next step\s*$/i.test(line.trim()))
  if (start < 0) return undefined
  let fence: string | undefined
  for (const line of lines.slice(start + 1)) {
    const marker = /^\s*(```|~~~)/.exec(line)?.[1]
    if (marker !== undefined && (fence === undefined || fence === marker)) {
      fence = fence === undefined ? marker : undefined
      continue
    }
    if (fence === undefined && /^#+\s/.test(line)) return undefined
    const first = line.trim()
    if (first === '') continue
    return first.length > NEXT_STEP_CHARS ? `${first.slice(0, NEXT_STEP_CHARS)}\u2026` : first
  }
  return undefined
}

// The prompt-bar settings come from files or the shell. An empty
// or unset value is its default. cs skips a file's value its check refuses,
// so a bad value here comes from the environment, or is a bar count of 0,
// which cs's whole-number check takes.
async function readBandOptions($: EngineInterface): Promise<BandOptions | { problem: string }> {
  const prompts = (fileValue('CS_BAND_PROMPTS') ?? await $.env.get("CS_BAND_PROMPTS"))?.trim()
  const prompt = (fileValue('CS_BAND_PROMPT') ?? await $.env.get("CS_BAND_PROMPT"))?.trim() || 'latest'
  const bars = (fileValue('CS_BAND_BARS') ?? await $.env.get("CS_BAND_BARS"))?.trim() || '10'
  if (prompt !== 'latest' && prompt !== 'read') return { problem: `CS_BAND_PROMPT is latest or read; got ${prompt}` }
  if (!/^\d+$/.test(bars) || Number(bars) < 1) return { problem: `CS_BAND_BARS is a whole number of 1 or more; got ${bars}` }
  return { prompts: prompts === '1', prompt, bars: Number(bars) }
}

// A handoff name the SessionStart hook loads: letters, digits and ._@-, at
// most 160 characters, so never one with a separator.
const PLAIN_NAME = /^[A-Za-z0-9._@-]{1,160}$/

// Armed means the marker names a handoff the SessionStart hook will accept
// after the /clear: a plain basename (PLAIN_NAME), a file in the store, and
// frontmatter that still says unconsumed. Whether cs trusts the
// session's control files is asked apart (sessionVetted), by each step that
// acts on the handoff, never by the band's drawing. A marker an aborted
// rotation left behind, or one naming a handoff since consumed, would offer a
// /clear that lands in a conversation with nothing to continue from, so it
// does not arm. One exists per render; the reads only while the marker is there.
async function handoffArmed($: EngineInterface): Promise<boolean> {
  return (await armedHandoff($)) !== undefined
}

// The armed handoff's text, read under the rule above; undefined when unarmed.
// Each marker names a handoff in its own store only: the vault's marker never
// arms from the plaintext store, nor the reverse. The marker is read rather
// than probed for, as queueRunning does: a read follows the .cs/private link
// the way the hook's own does, and a marker that cannot be read (absent, or
// behind a locked vault) arms nothing.
async function armedHandoff($: EngineInterface): Promise<string | undefined> {
  const cwd = await sessionFolder($)
  for (const [marker, store] of [[PRIVATE_MARKER, PRIVATE_HANDOFFS], [MARKER, HANDOFFS]]) {
    let name: string
    try {
      // The hook reads the marker with tr -d '[:space:]', which in the C
      // locale drops ASCII whitespace anywhere in it and keeps every other
      // character. This drops that same set.
      name = (await $.fs.read(`${cwd}/${marker}`)).replace(/[\t\n\v\f\r ]/g, '')
    } catch {
      continue
    }
    if (!PLAIN_NAME.test(name)) return undefined
    try {
      const text = await $.fs.read(`${cwd}/${store}/${name}`)
      return isUnconsumed(text) ? text : undefined
    } catch {
      return undefined
    }
  }
  return undefined
}

// Whether cs trusts the session's control files, by cs's own rule (the one
// SessionStart, the Stop hook and the queue verbs ask): while git tracks a
// file in .cs/local or .cs/private, a pull can put a marker there, and the
// SessionStart hook refuses the rotation it names. An answer cs cannot give
// is a no. Each new refusal is toasted once. Each answer starts a cs process
// (0.15-0.44 s measured), so only the steps that act ask: the session start's
// heartbeat, a countdown's start and zero, a forced /rotate, a press of the
// clear, rotate or filter chat button, and the emptying of the wrap marker
// (clearWrapped, as a prompt starts a turn) and of the press marker
// (clearPressed, at a main-loop turn's end or when the engine refuses the
// press's run).
async function sessionVetted($: EngineInterface, cwd: string): Promise<boolean> {
  const bin = await $.env.get("CS_BIN")
  let refusal: string | undefined
  if (!bin) {
    refusal = 'the launch did not say where cs is (CS_BIN)'
  } else {
    try {
      const result = await $.process.run([bin, '-vet-session', cwd], { timeoutMs: VET_TIMEOUT_MS })
      if (result.exitCode !== 0) {
        refusal = result.stderr.split('\n').filter(l => l.trim() !== '').slice(-1)[0] ?? `cs -vet-session exited ${result.exitCode}`
      }
    } catch (err) {
      refusal = `cs -vet-session did not run: ${String(err instanceof Error ? err.message : err)}`
    }
  }
  if (refusal !== undefined && refusal !== lastRefusal) $.ui.toast(TOASTS.noRotation(refusal))
  lastRefusal = refusal
  filterChatVetRefused = refusal !== undefined
  return refusal === undefined
}

// The refusal a vet that just failed left, for the record of it. Another vet
// answering in between can have taken it back.
const refusalNow = () => lastRefusal ?? REFUSAL_GONE

// The hooks' own rule (_handoff_is_unconsumed in hooks/cs-shared.sh): a
// frontmatter block opened by `---` on the first line and CLOSED by the next
// `---`, carrying `status: unconsumed` between them. A file the closing line
// never reaches (a truncated write) is not armed: the hook would refuse it,
// and a /clear on it would land in a conversation with nothing to continue.
export function isUnconsumed(text: string): boolean {
  const lines = text.split('\n')
  if (lines[0] !== '---') return false
  let matched = false
  for (const line of lines.slice(1)) {
    if (line === '---') return matched
    if (line === 'status: unconsumed') matched = true
  }
  return false
}

// The count's colour for this session and terminal, a settings file's
// background and theme first. Each name is a literal: `claude plugin validate`
// lists what a module reads.
async function rampColor($: EngineInterface, secs: number): Promise<string | undefined> {
  const { bg, theme } = await themeAndBackground($)
  return countdownColor(secs, await sessionColor($), bg, theme)
}

// The session's colour name as cs recorded it in state, or undefined.
async function sessionColor($: EngineInterface): Promise<string | undefined> {
  const state = await readState($)
  return state?.match(/^claude_session_color: *"?([^"\s]+)"?[ \t]*$/m)?.[1]
}

// The engine actions the rotate and wrap Buttons answer to. They carry no default
// chord and no engine handler is mounted for them (measured on 2.1.291 and
// 2.1.292), so the chord a person binds to one presses the Button, under the
// prompt as above it (measured on 2.1.322). The keys depend on that: a Claude
// Code that mounts a handler for either action takes Ctrl+X 1 or Ctrl+X 2
// from them without a word. KEEP IN SYNC with
// CS_ROTATE_WRAP_KEYS in lib/01-manifests.sh, which binds them.
export const ROTATE_ACTION = 'strip:jump1'
export const WRAP_ACTION = 'strip:jump2'

// The cs setting CS_FILTER_CHAT, as cs resolves it: the environment pins it,
// else this session's file, else this machine's, the last `1` or `0` line of
// a file winning, and off when none says (KEEP IN SYNC with readFilterChat in
// mods/cs-filter-chat/hooks/session.ts and _cs_config_read in lib/03-config.sh).
// Read from the files at each render, not from fileSettings: cs-filter-chat's
// /filter-chat writes the setting through cs and invalidates ui.render with no
// turn boundary, and fileSettings is read only at session start and turn
// edges, so the key would show the old value until the next prompt and a
// press would flip from it. The two mods cannot import each other's reader.
async function readFilterChat($: EngineInterface): Promise<boolean> {
  const pin = await $.env.get('CS_FILTER_CHAT')
  if (pin) return pin === '1'
  const xdg = await $.env.get('XDG_CONFIG_HOME')
  const home = await $.env.get('HOME')
  // A relative XDG_CONFIG_HOME counts as unset, as the XDG spec has it (KEEP IN
  // SYNC with _cs_config_dir_resolve in lib/03-config.sh).
  const machine = xdg?.startsWith('/') ? `${xdg}/cs/config` : home ? `${home}/.config/cs/config` : undefined
  let complaint: string | undefined
  let on: boolean | undefined
  for (const path of [`${await sessionFolder($)}/.cs/local/config`, machine]) {
    if (path === undefined || on !== undefined) continue
    try {
      on = filterChatFlag(await $.fs.read(path))
    } catch (err) {
      const message = String(err instanceof Error ? err.message : err)
      if (!message.endsWith(' failed: ENOENT')) complaint ??= LOGS.filterChatUnread(message)
    }
  }
  if (complaint !== undefined && complaint !== filterChatComplaint) $.ui.log(complaint)
  filterChatComplaint = complaint
  return on ?? false
}

function filterChatFlag(text: string): boolean | undefined {
  let flag: boolean | undefined
  for (const line of text.split('\n')) {
    const at = line.indexOf('=')
    if (at < 0 || line.slice(0, at) !== 'CS_FILTER_CHAT') continue
    const value = line.slice(at + 1)
    if (value === '1' || value === '0') flag = value === '1'
  }
  return flag
}

async function pressFilterChat($: EngineInterface) {
  if (filterChatPressPending !== undefined) return filterChatPressPending
  const pending = (async () => {
    try {
      const cwd = await sessionFolder($)
      if (!(await sessionVetted($, cwd))) return
      const bin = await $.env.get("CS_BIN")
      const name = await csSessionName($, cwd)
      if (!bin || name === undefined) throw new Error('cs named no session for this directory')
      const on = !(await readFilterChat($))
      const result = await $.process.run([bin, name, '-config', 'set', 'CS_FILTER_CHAT', on ? '1' : '0'], { timeoutMs: VET_TIMEOUT_MS })
      if (result.exitCode !== 0) throw new Error(result.stderr.split('\n').filter(l => l.trim() !== '').slice(-1)[0] ?? `cs -config set exited ${result.exitCode}`)
    } catch (err) {
      $.ui.toast(TOASTS.filterChatFailed(String(err instanceof Error ? err.message : err)))
    } finally {
      $.ui.invalidate('ui.render')
    }
  })()
  filterChatPressPending = pending
  try {
    await pending
  } finally {
    if (filterChatPressPending === pending) filterChatPressPending = undefined
  }
}

// The chord keybindings.json binds to each action in the Global context, as
// the person wrote it. Claude Code reads that file from CLAUDE_CONFIG_DIR, else
// ~/.claude; an encrypted session's config dir holds a link to the shell's
// file, so this reads the file Claude Code reads. An unreadable or malformed
// file, or a key unbound with null, binds nothing.
async function boundChords($: EngineInterface): Promise<Record<string, string>> {
  const dir = (await $.env.get("CLAUDE_CONFIG_DIR")) || `${await $.env.get("HOME")}/.claude`
  let doc: any
  try {
    doc = JSON.parse(await $.fs.read(`${dir}/keybindings.json`))
  } catch {
    return {} // no file, or not JSON: no chord to spell
  }
  const chords: Record<string, string> = {}
  for (const block of Array.isArray(doc?.bindings) ? doc.bindings : []) {
    if (block?.context !== 'Global' || typeof block.bindings !== 'object' || block.bindings === null) continue
    for (const [chord, action] of Object.entries(block.bindings)) {
      if (typeof action === 'string' && chords[action] === undefined) chords[action] = chord
    }
  }
  return chords
}

async function readState($: EngineInterface): Promise<string | undefined> {
  try {
    return await $.fs.read(`${await sessionFolder($)}/.cs/local/state`)
  } catch {
    return undefined // no state: not a session cs launched
  }
}

// The session's folder: the one this claude leads, else the conversation's cwd.
async function sessionFolder($: EngineInterface): Promise<string> {
  return (await ledFolder($)) ?? (await $.session.cwd())
}

// KEEP IN SYNC with the rule of ledFolder in mods/cs-update.
// The session folder this claude leads; undefined when it leads none. A shell
// command that holds `cd dir && ...` leaves the conversation's cwd in dir, so
// the cwd alone does not say where the session is. The launch exports the
// folder as CLAUDE_SESSION_DIR, as the hooks read it first, and that is the
// answer when the sessions root names the folder and its state names this
// conversation. Every claude started under the launch inherits the variable (a
// `claude -p` the lead ran, a claude opened in another project): the state
// names none of them, as only the lead's SessionStart binds it, so each keeps
// its own cwd and what the cwd makes it. A /clear opens a conversation the
// state names only once SessionStart has bound it: until then it names the one
// this claude led before, which answers too. A state that names neither says
// another claude took the lead.
async function ledFolder($: EngineInterface): Promise<string | undefined> {
  const launched = await $.env.get("CLAUDE_SESSION_DIR")
  if (!launched) return undefined
  if (ledAs !== undefined && (await stateNamesConversation($, launched, ledAs))) return launched
  const id = await $.session.id()
  if (!(await isCsSession($, launched)) || !(await stateNamesConversation($, launched, id))) return undefined
  ledAs = id
  return launched
}

// Whether the state of the session in directory `dir` names conversation `id`
// as the one cs launched. The value may be quoted and may carry trailing
// spaces, as cs's own state readers allow.
async function stateNamesConversation($: EngineInterface, dir: string, id: string): Promise<boolean> {
  let state: string
  try {
    state = await $.fs.read(`${dir}/.cs/local/state`)
  } catch {
    return false // no state: not a session cs launched
  }
  const lead = state.match(/^claude_session_id: *"?([^"\s]+)"?[ \t]*$/m)?.[1]
  return lead === id
}

// KEEP IN SYNC with isCsSession and resolvedPath in mods/cs-update (the two
// mods deploy as separate plugins and share no module).
// Whether directory `cwd` is a cs session. Nothing inside a directory can
// prove it: a cloned repository may carry any file under .cs/, .cs/local
// included. The sessions root ($CS_SESSIONS_ROOT, else ~/.claude-sessions) is
// what a clone cannot carry: the directory is a session when the root's entry
// under its own name, or under the session_name an adopted session's state
// records, lands on the directory itself. The recorded name is only a
// candidate, so it may not reach outside the root. Identity is by resolved
// path, as the hooks compare by inode: a link at the root and a home reached
// through a symlink each spell the same directory another way.
async function isCsSession($: EngineInterface, cwd: string): Promise<boolean> {
  return (await csSessionName($, cwd)) !== undefined
}

// The name under which the sessions root holds directory `cwd`, by the rule
// isCsSession states; undefined when it holds it under none.
async function csSessionName($: EngineInterface, cwd: string): Promise<string | undefined> {
  const root = await sessionsRoot($)
  if (root === undefined) return undefined
  const here = await resolvedPath($, cwd)
  if (here === undefined) return undefined
  const dir = cwd.replace(/\/+$/, '')
  const names = [dir.slice(dir.lastIndexOf('/') + 1)]
  let state = ''
  try {
    state = await $.fs.read(`${cwd}/.cs/local/state`)
  } catch {
    // no state: only the directory's own name is a candidate
  }
  const recorded = state.match(/^session_name: *"?([^"\s/]+)"?[ \t]*$/m)?.[1]
  if (recorded !== undefined && recorded !== '.' && recorded !== '..') names.push(recorded)
  for (const name of names) {
    if ((await resolvedPath($, `${root}/${name}`)) === here) return name
  }
  return undefined
}

// $CS_SESSIONS_ROOT, else ~/.claude-sessions; undefined with neither set.
async function sessionsRoot($: EngineInterface): Promise<string | undefined> {
  const home = await $.env.get('HOME')
  return (await $.env.get('CS_SESSIONS_ROOT')) || (home ? `${home}/.claude-sessions` : undefined)
}

// Where `path` lands once every link is followed; undefined when it leads
// nowhere or cannot be read, which proves nothing about a session.
async function resolvedPath($: EngineInterface, path: string): Promise<string | undefined> {
  try {
    return (await $.fs.stat(path, { resolve: true })).realPath
  } catch {
    return undefined
  }
}

// Only the lead conversation of a cs session may be offered a rotation, or the
// queue's start key: the Stop hook drains on the lead's turns alone. The
// rotate skill refuses outside a cs session, .cs/local/disabled opts a
// directory out of cs entirely, and the handoff it writes carries the UUID in
// .cs/local/state, which belongs to the one conversation cs launched: a
// teammate claude in the same directory would arm the lead's marker under the
// lead's identity. The checks run only once the band has a button to draw.
async function ownsRotation($: EngineInterface): Promise<boolean> {
  const cwd = await sessionFolder($)
  const local = `${cwd}/.cs/local`
  if (!(await $.fs.exists(local)) || (await $.fs.exists(`${local}/disabled`))) return false
  if (!(await isCsSession($, cwd))) return false
  return stateNamesConversation($, cwd, await $.session.id())
}

// The features word's press: /finish as if typed, on the one feature ready,
// or bare ('') to list them and ask which.
// The word keeps no press after one: the next answer from cs gives it back.
async function pressFinish($: EngineInterface, task: string) {
  if (featuresWord !== undefined) featuresWord = { label: featuresWord.label }
  $.ui.invalidate('ui.render')
  await $.command.run({ command: 'finish', args: task }).catch(err => {
    $.ui.toast(TOASTS.finishFailed(task, String(err instanceof Error ? err.message : err)))
  })
}

// Runs the rotate skill as if the person had typed /rotate: the skill draws
// the purpose from the conversation itself.
async function rotate($: EngineInterface) {
  await $.command.run({ command: 'rotate', args: '' })
}

// The rotate button's press. The skill ends by arming a marker in .cs/local,
// so the press asks cs first, as the forced /rotate does before it runs. It
// then names the conversation in PRESSED for the rotation to read; a run the
// engine refuses runs no turn, so the press empties it again itself. A key
// drawn before a turn started is still on screen for a moment once it runs,
// and its chord is bound all along: that press runs nothing.
async function pressRotate($: EngineInterface) {
  if (turnRunning()) return $.ui.toast(TOASTS.midTurn('/rotate'))
  const cwd = await sessionFolder($)
  if (!(await sessionVetted($, cwd))) return
  await $.fs.write(`${cwd}/${PRESSED}`, `${await $.session.id()}\n`)
  try {
    await rotate($)
  } catch (err) {
    await clearPressed($)
    throw err
  }
}

// Empties PRESSED while it names this conversation. A marker git tracks stays
// as git has it, like every control file then. One that cannot be emptied
// would make a later typed /rotate read as pressed, so that is said, and the
// caller goes on.
async function clearPressed($: EngineInterface) {
  const cwd = await sessionFolder($)
  let marker: string
  try {
    marker = (await $.fs.read(`${cwd}/${PRESSED}`)).trim()
  } catch {
    return // no press has been made here
  }
  if (marker === '' || marker !== (await $.session.id())) return
  if (!(await sessionVetted($, cwd))) return
  await $.fs.write(`${cwd}/${PRESSED}`, '')
    .catch(err => $.ui.toast(TOASTS.pressedNotEmptied(String(err))))
}

// /wrap's last pass writes WRAPPED naming the conversation it ran in
// (CLAUDE_CODE_SESSION_ID, so a teammate's wrap names the teammate), so a wrap
// that finished is the conversation's latest act and the key has nothing to
// offer. The next turn started from a prompt clears it. A summary written any
// other way proves nothing.
async function wrapFinished($: EngineInterface): Promise<boolean> {
  const marker = await readWrapped($)
  return marker !== '' && marker === (await $.session.id())
}

async function clearWrapped($: EngineInterface) {
  const marker = await readWrapped($)
  if (marker === '' || marker !== (await $.session.id())) return
  // A marker git tracks stays as git has it, like every control file then.
  if (!(await sessionVetted($, await sessionFolder($)))) return
  await $.fs.write(`${await sessionFolder($)}/${WRAPPED}`, '').catch(() => {})
}

async function readWrapped($: EngineInterface): Promise<string> {
  try {
    return (await $.fs.read(`${await sessionFolder($)}/${WRAPPED}`)).trim()
  } catch {
    return '' // no wrap has finished here
  }
}

// `2` asks before running /wrap: it replaces .cs/summary.md and runs two Opus
// passes before the narrative rotation, so a key that may have been meant for
// the composer opens the engine's own dialog rather than acting on the press.
async function askToWrap($: EngineInterface) {
  if (turnRunning()) return $.ui.toast(TOASTS.midTurn('/wrap'))
  let answer: string
  try {
    answer = await $.ui.ask(ASKS.wrap.question, { header: ASKS.wrap.header, options: ASKS.wrap.options })
  } catch {
    return // dismissed, or a `-p` run with nobody to ask
  }
  if (answer !== WRAP_YES) return
  try {
    await $.command.run({ command: 'wrap', args: '' })
  } catch (err) {
    $.ui.toast(TOASTS.wrapFailed(String(err)))
  }
}

// An armed or draining queue is already on its way; only bin/cs and the Stop
// hook write the file, and no file is an idle queue.
// An encrypted session keeps its queue behind .cs/private (a link into its
// vault), every other session in .cs/local. A file that cannot be read (absent,
// or behind a locked vault) says nothing about the queue.
async function queueRunning($: EngineInterface): Promise<boolean> {
  const cwd = await sessionFolder($)
  for (const dir of ['private', 'local']) {
    let state: string
    try {
      state = (await $.fs.read(`${cwd}/.cs/${dir}/queue.state`)).trim()
    } catch {
      continue
    }
    return state === 'armed' || state === 'draining'
  }
  return false
}

// How many tasks are queued, whether or not the queue runs them; 0 when it is
// empty or cannot be read. The queue is one file per task, behind .cs/private
// in an encrypted session (where a locked vault lists nothing) and in
// .cs/local otherwise.
async function queueLength($: EngineInterface): Promise<number> {
  const cwd = await sessionFolder($)
  const dir = (await $.fs.exists(`${cwd}/.cs/private`)) ? 'private' : 'local'
  let entries: { kind: string }[]
  try {
    entries = await $.fs.list(`${cwd}/.cs/${dir}/queue`)
  } catch {
    return 0 // no queue directory: nothing queued
  }
  return entries.filter(entry => entry.kind === 'file').length
}

// How many mails wait unread: cs delivers each as one .json file in the
// session's mailbox new/, where it stays until `cs -msg` reads it. The
// mailbox sits behind .cs/private in an encrypted session (where a locked
// vault lists nothing) and in .cs/local otherwise; 0 when it cannot be read.
// Should the engine call a locked vault's dangling link absent, .cs/local is
// listed instead, where cs writes no mail beside that link: 0 again.
async function unreadMail($: EngineInterface): Promise<number> {
  const cwd = await sessionFolder($)
  const dir = (await $.fs.exists(`${cwd}/.cs/private`)) ? 'private' : 'local'
  let entries: { name: string; kind: string }[]
  try {
    entries = await $.fs.list(`${cwd}/.cs/${dir}/mail/new`)
  } catch {
    return 0 // no mailbox: no mail
  }
  return entries.filter(entry => entry.kind === 'file' && entry.name.endsWith('.json')).length
}

// How many tasks are queued while nothing runs them; 0 when the queue is
// armed or draining, empty, or cannot be read.
async function idleQueueLength($: EngineInterface): Promise<number> {
  const count = await queueLength($)
  if (count === 0 || (await queueRunning($))) return 0
  return count
}

// The start key's press: the offer bare /queue makes, for the tasks queued
// now. A queue started or emptied since the band drew is left alone.
async function pressQueueStart($: EngineInterface) {
  const bin = await $.env.get("CS_BIN")
  if (!bin) {
    $.ui.toast(TOASTS.queueNoBin)
    return
  }
  const count = await idleQueueLength($)
  if (count > 0) await offerToStart($, bin, count)
}

// Asked after bare /queue has printed the list, so the tasks are on screen
// when the question is, and by the band's start key. Start arms the queue; Not
// yet leaves it as it is, and the band keeps offering its start key.
// Compact compacts the conversation first, then starts as Start does; a
// compaction that does not happen leaves the queue unarmed. Start and Compact
// then ask how the tasks run, before any compaction, so a dismissed second
// question starts and compacts nothing.
async function offerToStart($: EngineInterface, bin: string, count: number) {
  let answer: string
  try {
    const start = ASKS.queueStart(count)
    answer = await $.ui.ask(start.question, { header: start.header, options: start.options })
  } catch {
    return // dismissed, or a `-p` run with nobody to ask
  }
  if (answer !== QUEUE_START && answer !== QUEUE_COMPACT) return
  let how: string
  try {
    how = await $.ui.ask(ASKS.queueMode.question, { header: ASKS.queueMode.header, options: ASKS.queueMode.options })
  } catch {
    return
  }
  const mode = QUEUE_MODE_WORDS[how]
  if (mode === undefined) {
    // Free text typed under "Other" names no mode cs knows.
    $.ui.toast(TOASTS.queueModeUnknown(how))
    return
  }
  if (answer === QUEUE_COMPACT) {
    let reason: string | undefined
    try {
      const compacted = await $.session.compact()
      reason = 'skip' in compacted ? compacted.skip : undefined
    } catch (err) {
      reason = String(err instanceof Error ? err.message : err)
    }
    if (reason !== undefined) {
      $.ui.toast(TOASTS.notCompacted(reason))
      return
    }
  }
  let result: { exitCode: number; stdout: string; stderr: string }
  try {
    result = await $.process.run([bin, '-queue', 'start', ...mode])
  } catch (err) {
    $.ui.toast(TOASTS.queueStartFailed(String(err instanceof Error ? err.message : err)))
    return
  }
  if (result.exitCode !== 0) {
    const tail = result.stderr.split('\n').filter(l => l.trim() !== '').slice(-1)[0] ?? ''
    $.ui.toast(TOASTS.queueStartExited(result.exitCode, tail))
    return
  }
  if (turnRunning()) return
  try {
    await $.prompt.submit({ text: QUEUE_KICK })
  } catch (err) {
    $.ui.toast(TOASTS.queueKickFailed(String(err instanceof Error ? err.message : err)))
  }
}

// The clear button's press: the /clear runs only once cs says it trusts the
// session's control files, as at a countdown's zero. The press stops the count
// before it asks, so the zero tick cannot clear while cs answers, and only the
// latest press acts. Like the rotate key's, a press once a turn runs runs
// nothing, read again once cs answers: a turn started meanwhile with no
// prompt (a Stop hook's feedback) moves no press count.
async function pressClear($: EngineInterface) {
  if (clearing) return
  if (turnRunning()) {
    $.ui.toast(TOASTS.midTurn('/clear'))
    return recordClear($, CLEARS.keyRefused(TOASTS.midTurn('/clear')))
  }
  if (ticker) {
    stopCountdown($)
    recordClear($, CLEARS.stoppedByKey)
  }
  const press = ++pressCount
  const vetted = await sessionVetted($, await sessionFolder($))
  if (press !== pressCount) return recordClear($, CLEARS.keyOvertaken)
  if (!vetted) {
    stopCountdown($)
    return recordClear($, CLEARS.keyRefused(TOASTS.noRotation(refusalNow())))
  }
  if (turnRunning()) {
    $.ui.toast(TOASTS.midTurn('/clear'))
    return recordClear($, CLEARS.keyRefused(TOASTS.midTurn('/clear')))
  }
  await clearAndContinue($)
}

// /clear ends this conversation, and cs's SessionStart hook then starts the
// armed handoff's next step in the new one.
// Measured: the run resolves once the screen has cleared and a new transcript
// is open; the marker is the hook's to consume. From the count stopping to
// the run nothing here waits: a prompt landing in such a wait would find no
// count to stop, and the /clear would follow it.
async function clearAndContinue($: EngineInterface) {
  clearSeen = true
  if (ticker) stopCountdown($)
  clearing = true
  try {
    await $.command.run({ command: 'clear', args: '' })
  } catch (err) {
    clearSeen = false
    recordClear($, CLEARS.clearThrew(String(err)))
    throw err
  } finally {
    clearing = false
  }
  recordClear($, CLEARS.cleared)
}

// Starts the /finish watch. Whatever the record holds now belongs to an
// earlier run, so its steps count as shown: only what this /finish writes is
// toasted.
async function watchFinish($: EngineInterface) {
  const before = await readFinish($)
  if (before !== undefined) {
    finishShown.add(`${before.id}:started`)
    finishShown.add(`${before.id}:${before.step}`)
  }
  finishWatch = $.clock.every(FINISH_POLL_MS, () => followFinish($))
}

// One read of the record: toast a run's start and its outcome once each, keep
// the band's gate while a gate runs under a live pid, and end the watch once
// the turn is over with nothing running. A step whose pid is gone was left by
// a run that was killed: it is over, whatever it says.
async function followFinish($: EngineInterface) {
  const record = await readFinish($)
  let live = false
  let gate: typeof finishGate
  if (record !== undefined) {
    const outcome = FINISH_OUTCOMES.has(record.step)
    const key = `${record.id}:${outcome ? record.step : 'started'}`
    if (!finishShown.has(key)) {
      finishShown.add(key)
      $.ui.toast(finishToast(record))
    }
    live = !outcome && (await pidAlive($, record.pid))
    if (live && record.step === 'gate' && record.gate_started !== undefined) gate = { task: record.task, since: record.gate_started }
  }
  // While the band shows, every read redraws it: its elapsed time moves.
  if (gate !== undefined || finishGate !== undefined) $.ui.invalidate('ui.render')
  finishGate = gate
  if (finishTurnOver && !live) {
    finishWatch?.cancel()
    finishWatch = undefined
  }
}

// The toast for a record: the run starting, or its outcome.
export function finishToast(record: FinishRecord): string {
  const task = cutTask(record.task)
  switch (record.step) {
    case 'landed': return `landed ${task} ${record.sha.slice(0, 7)} -> ${(record.result ?? '').slice(0, 7)}`
    case 'refused': return `/finish ${task} refused: ${record.reason ?? ''}`
    case 'retired': return `retired ${task}`
    default: return `finishing ${task}`
  }
}

// The record as cs wrote it, from the vault's store first, as queueRunning
// reads; undefined when there is none. One cs did not write (hand-edited, or
// from another version) is said once and otherwise read as no record, since
// the watch would only repeat the complaint every second.
async function readFinish($: EngineInterface): Promise<FinishRecord | undefined> {
  const cwd = await sessionFolder($)
  for (const dir of ['private', 'local']) {
    let text: string
    try {
      text = await $.fs.read(`${cwd}/.cs/${dir}/${FINISH_RECORD}`)
    } catch {
      continue // absent, or behind a locked vault
    }
    const record = parseFinish(text)
    if (record === undefined) finishProblem($, TOASTS.finishRecordUnread(dir))
    return record
  }
  return undefined
}

export function parseFinish(text: string): FinishRecord | undefined {
  let r: unknown
  try {
    r = JSON.parse(text)
  } catch {
    return undefined
  }
  if (typeof r !== 'object' || r === null) return undefined
  const o = r as Record<string, unknown>
  if (typeof o.id !== 'string' || typeof o.task !== 'string' || typeof o.sha !== 'string' || typeof o.step !== 'string') return undefined
  if (typeof o.pid !== 'number' || !Number.isInteger(o.pid) || o.pid <= 0) return undefined
  if (o.gate_started !== undefined && typeof o.gate_started !== 'number') return undefined
  if (o.step === 'landed' && typeof o.result !== 'string') return undefined
  if (o.step === 'refused' && typeof o.reason !== 'string') return undefined
  return {
    id: o.id, pid: o.pid, task: o.task, sha: o.sha, step: o.step,
    gate_started: o.gate_started as number | undefined,
    result: typeof o.result === 'string' ? o.result : undefined,
    reason: typeof o.reason === 'string' ? o.reason : undefined,
  }
}

// Whether the cs process that wrote a step still runs: `kill -0` sends no
// signal, it only asks. A check that cannot run is said once and counts as
// not running, so a band never outlives what it stands for.
async function pidAlive($: EngineInterface, pid: number): Promise<boolean> {
  try {
    return (await $.process.run(['kill', '-0', String(pid)])).exitCode === 0
  } catch (err) {
    finishProblem($, TOASTS.finishPidUnknown(String(err instanceof Error ? err.message : err)))
    return false
  }
}

function finishProblem($: EngineInterface, toast: string) {
  if (finishProblemShown) return
  finishProblemShown = true
  $.ui.toast(toast)
}

// The time since a gate started, as the band shows it: 42s, 1m 05s.
export function gateElapsed(secs: number): string {
  if (secs < 60) return `${secs}s`
  return `${Math.floor(secs / 60)}m ${String(secs % 60).padStart(2, '0')}s`
}

// The band's word while a /finish gate runs: the task and the time since
// the gate started; undefined at any other time.
async function gateWord($: EngineInterface): Promise<string | undefined> {
  if (finishGate === undefined) return undefined
  const secs = Math.max(0, Math.floor((await $.clock.now()) / 1000) - finishGate.since)
  return `finishing ${cutTask(finishGate.task)} \u00b7 gate ${gateElapsed(secs)}`
}
