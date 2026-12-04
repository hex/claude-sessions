// ABOUTME: Checks the prompt ink through the engine test kit: with filter chat off, a prompt typed in the composer draws in the you ink while CS_PROMPT_INK_DISABLE is unset, and every other row keeps the engine's drawing.
// ABOUTME: Test hooks stand in for cs's porcelain answer, the environment, the session's files and the engine's own drawing beneath the mod.
import { expect, test } from 'claude-code/testing'
import type { On, PromptOrigin } from 'claude-code'

const CS_BIN = '/bin/cs'
const LIST = [CS_BIN, '-config', 'list', '--porcelain']
const PASSED = { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false }

/** cs's porcelain record for CS_PROMPT_INK_DISABLE: `value` is the ninth field (`-` for none), `source` the tenth. */
const record = (value: string, source: string) =>
  ['CS_PROMPT_INK_DISABLE', 'Terminal', 'Colour my prompts', 'flagoff', '-', 'off', 'now', 'applies by your next prompt', value, source, '-', 'Draws each prompt you type.'].join('\t')

type World = { porcelain: string; pin?: string; filterChat: '0' | '1'; noBin?: true }

/**
 * A cs session at /session that cs trusts: its filter chat file says
 * `filterChat`, cs answers `-config list --porcelain` with `porcelain`, and
 * the environment pins CS_PROMPT_INK_DISABLE to `pin` and, unless `noBin`,
 * names cs as CS_BIN. Every process, log
 * and invalidate is recorded; the engine draws each row as `engine prompt`.
 */
function world(on: On, w: World) {
  const seen = { runs: [] as string[][], logs: [] as string[], invalidations: 0, engine: 0 }
  on('env.get', ($, e) => ({ value: e.name === 'CS_BIN' ? (w.noBin ? undefined : CS_BIN) : e.name === 'CLAUDE_SESSION_NAME' ? 'alpha' : e.name === 'CS_PROMPT_INK_DISABLE' ? w.pin : undefined }))
  on('session.cwd', () => ({ value: '/session' }))
  on('fs.read', ($, e) => e.path === '/session/.cs/local/config' ? { value: `CS_FILTER_CHAT=${w.filterChat}\n` } : { deny: 'ENOENT: no such file or directory' })
  on('fs.exists', ($, e) => ({ value: e.path === '/session/.cs/local' }))
  on('process.run', ($, e) => {
    seen.runs.push([...e.argv])
    return { value: e.argv.join(' ') === LIST.join(' ') ? { ...PASSED, stdout: w.porcelain } : PASSED }
  })
  on('ui.log', ($, e) => { seen.logs.push(e.text); return { value: undefined } })
  on('ui.invalidate', ($, e, next) => { seen.invalidations++; return next(e) })
  on('ui.render', { component: 'UserMessage' }, ($, e) => { seen.engine++; return $.ui.resolve(e).Text({ children: 'engine prompt' }) })
  return seen
}

const row = (text: string, origin: PromptOrigin, requestId: string, from?: { name: string }) =>
  ({ plugin: 'cs-filter-chat', surface: 'terminal', component: 'UserMessage', requestId, props: { text, origin, isExpanded: false, ...(from ? { from } : {}) } } as const)

const textsOf = async (mounted: { findAll: (q: { type: string }) => Promise<{ text?: string }[]> }) => (await mounted.findAll({ type: 'Text' })).map(text => text.text)

test('with filter chat off and the setting unset, a composer row draws the bold ❯ and your text in the you ink, a slash command its name in the ink and its arguments dim, each over the engine drawing it still ran', async ($, on) => {
  const seen = world(on, { porcelain: `${record('-', 'default')}\n`, filterChat: '0' })
  const plain = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  const mark = await plain.find({ type: 'Text', text: '❯' })
  const text = await plain.find({ type: 'Text', text: 'Read the notes' })
  expect([mark?.props.color, mark?.props.bold, text?.props.color]).toEqual(['remember', true, 'remember'])
  expect(await textsOf(plain)).toEqual(['❯', 'Read the notes'])
  const command = await $.ui.mount(row('/review the branch', { kind: 'composer' }, 'command'))
  const name = await command.find({ type: 'Text', text: '/review' })
  const args = await command.find({ type: 'Text', text: 'the branch' })
  expect([name?.props.color, name?.props.dimColor, args?.props.color, args?.props.dimColor]).toEqual(['remember', undefined, undefined, true])
  expect(seen.engine).toBe(2)
  expect(seen.runs).toEqual([LIST])
  expect(seen.logs).toEqual([])
  await plain.unmount()
  await command.unmount()
})

test('with the you ink set to success, the composer row draws in success', { options: { youInk: 'success' } }, async ($, on) => {
  world(on, { porcelain: `${record('-', 'default')}\n`, filterChat: '0' })
  const plain = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect([(await plain.find({ type: 'Text', text: '❯' }))?.props.color, (await plain.find({ type: 'Text', text: 'Read the notes' }))?.props.color]).toEqual(['success', 'success'])
  await plain.unmount()
})

test('with filter chat off and the setting unset, a peer, a sent message, a task notification, a teammate, hook feedback, an unstamped row and a bridge row keep the engine drawing', async ($, on) => {
  const seen = world(on, { porcelain: `${record('-', 'default')}\n`, filterChat: '0' })
  const rows: [string, PromptOrigin, { name: string }?][] = [
    ['Another session finished', { kind: 'peer' }, { name: 'bob' }],
    ['Ready for review', { kind: 'peer-send-message' }],
    ['Agent "Read the notes" completed', { kind: 'task-notification' }],
    ['Ready', { kind: 'unclassified' }, { name: 'alice' }],
    ['Stop hook feedback:\nTests need another pass', { kind: 'unclassified' }],
    ['Read the notes', { kind: 'unclassified' }],
    ['Read the notes', { kind: 'bridge' }],
  ]
  for (const [index, [text, origin, from]] of rows.entries()) {
    const mounted = await $.ui.mount(row(text, origin, `row-${index}`, from))
    expect(await textsOf(mounted)).toEqual(['engine prompt'])
    await mounted.unmount()
  }
  expect(seen.engine).toBe(rows.length)
})

for (const [name, w] of [
  ['the session file sets it to 1', { porcelain: `${record('1', 'session')}\n`, filterChat: '0' }],
  ['this machine\'s file sets it to 1', { porcelain: `${record('1', 'machine')}\n`, filterChat: '0' }],
  ['the environment pins it to 1 and no file sets it', { porcelain: `${record('1', 'shell')}\n`, pin: '1', filterChat: '0' }],
] as const) test(`with filter chat off and ${name}, a composer row keeps the engine drawing`, async ($, on) => {
  const seen = world(on, w)
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['engine prompt'])
  expect(seen.runs).toEqual([LIST])
  await mounted.unmount()
})

test('a session file that sets it to 0 outranks an environment pin of 1, as cs resolves a setting', async ($, on) => {
  world(on, { porcelain: `${record('0', 'session')}\n`, pin: '1', filterChat: '0' })
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  await mounted.unmount()
})

test('without CS_BIN, the environment alone answers and no process starts: unset draws the ink, a pin of 1 keeps the engine drawing', async ($, on) => {
  const seen = world(on, { porcelain: '', filterChat: '0', noBin: true })
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  await mounted.unmount()
  expect(seen.runs).toEqual([])
  expect(seen.logs).toEqual([])
})

test('without CS_BIN and with the environment pinning it to 1, a composer row keeps the engine drawing', async ($, on) => {
  const seen = world(on, { porcelain: '', pin: '1', filterChat: '0', noBin: true })
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['engine prompt'])
  await mounted.unmount()
  expect(seen.runs).toEqual([])
})

test('with filter chat off and the setting unset, a composer row that reports itself expanded keeps the engine drawing', async ($, on) => {
  const seen = world(on, { porcelain: `${record('-', 'default')}\n`, filterChat: '0' })
  const expanded = { ...row('Read the notes', { kind: 'composer' }, 'expanded'), props: { text: 'Read the notes', origin: { kind: 'composer' }, isExpanded: true } } as const
  const mounted = await $.ui.mount(expanded)
  expect(await textsOf(mounted)).toEqual(['engine prompt'])
  await mounted.unmount()
  expect(seen.engine).toBe(1)
})

test('with filter chat on, a composer row draws as filter chat draws it whatever the setting says', async ($, on) => {
  world(on, { porcelain: `${record('1', 'session')}\n`, filterChat: '1' })
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  const peer = await $.ui.mount(row('Another session finished', { kind: 'peer' }, 'peer', { name: 'bob' }))
  expect(await textsOf(peer)).toEqual([])
  await mounted.unmount()
  await peer.unmount()
})

test('a change in the /cs pane applies by the next prompt: a main-loop turn reads cs again and redraws once when the setting moved, a subagent\'s turn reads nothing', async ($, on) => {
  const w: World = { porcelain: `${record('-', 'default')}\n`, filterChat: '0' }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  w.porcelain = `${record('1', 'session')}\n`
  await $.turn.start({ text: 'go on', turnId: 'turn-1', agentId: 'helper' })
  await mounted.redraw()
  expect([seen.runs.length, seen.invalidations, await textsOf(mounted)]).toEqual([1, 0, ['❯', 'Read the notes']])
  await $.turn.start({ text: 'go on', turnId: 'turn-2' })
  await mounted.redraw()
  expect([seen.runs.length, seen.invalidations, await textsOf(mounted)]).toEqual([2, 1, ['engine prompt']])
  await $.turn.start({ text: 'again', turnId: 'turn-3' })
  await mounted.redraw()
  expect([seen.runs.length, seen.invalidations, await textsOf(mounted)]).toEqual([3, 1, ['engine prompt']])
  await mounted.unmount()
})

test('an answer cs cannot give keeps the last value cs gave and is logged once to the debug log', async ($, on) => {
  const w: World = { porcelain: `${record('1', 'session')}\n`, filterChat: '0' }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['engine prompt'])
  w.porcelain = 'not a record\n'
  await $.turn.start({ text: 'go on', turnId: 'turn-1' })
  await $.turn.start({ text: 'go on', turnId: 'turn-2' })
  await mounted.redraw()
  expect([await textsOf(mounted), seen.logs]).toEqual([['engine prompt'], ['cs -config list printed a record cs-filter-chat cannot read: "not a record"']])
  await mounted.unmount()
})
