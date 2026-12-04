// ABOUTME: Checks the prompt ink through the engine test kit: with filter chat off, a prompt typed in the composer draws in the you ink while CS_PROMPT_INK_DISABLE is unset, and every other row keeps the engine's drawing.
// ABOUTME: Test hooks stand in for the environment, the session's and this machine's settings files, cs (which the prompt ink never runs) and the engine's own drawing beneath the mod.
import { expect, test } from 'claude-code/testing'
import type { On, PromptOrigin } from 'claude-code'

const SESSION_CONFIG = '/session/.cs/local/config'
const MACHINE_CONFIG = '/home/.config/cs/config'
const FAILED = { exitCode: 1, stdout: '', stderr: 'cs failed\n', isStdoutTruncated: false, isStderrTruncated: false }
const PASSED = { ...FAILED, exitCode: 0, stderr: '' }

/** A file's text, or the error its read fails with. */
type FileState = string | { readonly deny: string }
type World = { session?: FileState; machine?: FileState; pin?: string; filterChat: '0' | '1'; noBin?: true; noLocal?: true; refused?: true; commands?: string[]; failPins?: number; hold?: Hold; pinHold?: Hold; failLists?: number; machineRead?: () => void }
/** Holds the second read of the session's settings file, the prompt ink's first after filter chat's: `reached` settles when it starts, and it answers what it found then once `release` is called. */
type Hold = { reached: Promise<void>; reach: () => void; release: () => void; released: Promise<void>; passed: number; used?: true }

function hold(): Hold {
  let reach = () => {}
  let release = () => {}
  const reached = new Promise<void>(resolve => { reach = resolve })
  const released = new Promise<void>(resolve => { release = resolve })
  return { reached, reach, release, released, passed: 0 }
}

/**
 * A cs session at /session that cs trusts. Its settings file holds
 * CS_FILTER_CHAT=`filterChat` then `session` (EACCES-style states fail the
 * read), this machine's file at $HOME/.config/cs/config holds `machine`, the
 * environment pins CS_PROMPT_INK_DISABLE to `pin`, and CS_BIN names cs unless
 * `noBin`. With `noLocal` the directory has no .cs/local and so no settings
 * file. cs vets the session unless `refused`; any other cs run fails, so a
 * reading that leaned on cs would show. The first `failPins` reads of
 * CS_PROMPT_INK_DISABLE fail, `hold` holds the prompt ink's first read of
 * the session's file, `pinHold` holds the first read of
 * CS_PROMPT_INK_DISABLE and then fails it, and the first `failLists` asks
 * for the command list fail. Every process, log and invalidate is recorded; the
 * engine draws each row as `engine prompt`. `commands` are the slash commands
 * Claude Code lists.
 */
function world(on: On, w: World) {
  const seen = { runs: [] as string[][], logs: [] as string[], invalidations: 0, engine: 0, lists: 0 }
  on('env.get', async ($, e) => {
    if (e.name === 'CS_PROMPT_INK_DISABLE' && w.pinHold && !w.pinHold.used) {
      w.pinHold.used = true
      w.pinHold.reach()
      await w.pinHold.released
      return { deny: 'the environment could not be read' }
    }
    if (e.name === 'CS_PROMPT_INK_DISABLE' && w.failPins) {
      w.failPins--
      return { deny: 'the environment could not be read' }
    }
    return { value: e.name === 'CS_BIN' ? (w.noBin ? undefined : '/bin/cs') : e.name === 'CLAUDE_SESSION_NAME' ? 'alpha' : e.name === 'HOME' ? '/home' : e.name === 'CS_PROMPT_INK_DISABLE' ? w.pin : undefined }
  })
  on('session.cwd', () => ({ value: '/session' }))
  on('fs.read', async ($, e) => {
    const state = e.path === SESSION_CONFIG && w.noLocal ? undefined : e.path === SESSION_CONFIG ? (typeof w.session === 'object' ? w.session : { text: `CS_FILTER_CHAT=${w.filterChat}\n${w.session ?? ''}` }) : e.path === MACHINE_CONFIG ? (typeof w.machine === 'object' ? w.machine : w.machine === undefined ? undefined : { text: w.machine }) : undefined
    if (e.path === SESSION_CONFIG && w.hold && !w.hold.used && w.hold.passed++ === 1) {
      w.hold.used = true
      w.hold.reach()
      await w.hold.released
    }
    if (e.path === MACHINE_CONFIG) w.machineRead?.()
    if (state === undefined) return { deny: 'ENOENT: no such file or directory' }
    return 'deny' in state ? { deny: state.deny } : { value: state.text }
  })
  on('fs.exists', ($, e) => ({ value: e.path === '/session/.cs/local' && !w.noLocal }))
  on('process.run', ($, e) => {
    seen.runs.push([...e.argv])
    return { value: e.argv[1] === '-vet-session' && !w.refused ? PASSED : FAILED }
  })
  on('command.list', () => {
    seen.lists++
    if (w.failLists) {
      w.failLists--
      return { deny: 'the commands could not be listed' }
    }
    return { value: (w.commands ?? []).map(name => ({ name, description: name, source: 'plugin' as const })) } })
  on('ui.log', ($, e) => { seen.logs.push(e.text); return { value: undefined } })
  on('ui.invalidate', ($, e, next) => { seen.invalidations++; return next(e) })
  on('ui.render', { component: 'UserMessage' }, ($, e) => { seen.engine++; return $.ui.resolve(e).Text({ children: 'engine prompt' }) })
  return seen
}

const row = (text: string, origin: PromptOrigin, requestId: string, from?: { name: string }) =>
  ({ plugin: 'cs-filter-chat', surface: 'terminal', component: 'UserMessage', requestId, props: { text, origin, isExpanded: false, ...(from ? { from } : {}) } } as const)

const textsOf = async (mounted: { findAll: (q: { type: string }) => Promise<{ text?: string }[]> }) => (await mounted.findAll({ type: 'Text' })).map(text => text.text)

test('with filter chat off and the setting unset, a composer row draws the bold ❯ and your text in the you ink, a slash command its name in the ink and its arguments dim, each over the engine drawing it still ran, and no process starts', async ($, on) => {
  const seen = world(on, { filterChat: '0', commands: ['review'] })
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
  expect(seen.runs).toEqual([])
  expect(seen.logs).toEqual([])
  await plain.unmount()
  await command.unmount()
})

test('a prompt that starts with a slash word Claude Code lists no command for draws as an ordinary prompt, and one it lists draws as a command, a plugin\'s and one with no arguments included', async ($, on) => {
  world(on, { filterChat: '0', commands: ['clear', 'review', 'cs-images:show-image'] })
  const words = await $.ui.mount(row('/tmp is full of logs', { kind: 'composer' }, 'words'))
  const text = await words.find({ type: 'Text', text: '/tmp is full of logs' })
  expect([await textsOf(words), text?.props.color, text?.props.dimColor]).toEqual([['❯', '/tmp is full of logs'], 'remember', undefined])
  const clear = await $.ui.mount(row('/clear', { kind: 'composer' }, 'clear'))
  expect([await textsOf(clear), (await clear.find({ type: 'Text', text: '/clear' }))?.props.color]).toEqual([['❯', '/clear'], 'remember'])
  const skill = await $.ui.mount(row('/cs-images:show-image the diagram', { kind: 'composer' }, 'skill'))
  expect([await textsOf(skill), (await skill.find({ type: 'Text', text: 'the diagram' }))?.props.dimColor]).toEqual([['❯', '/cs-images:show-image', 'the diagram'], true])
  await words.unmount()
  await clear.unmount()
  await skill.unmount()
})

test('a slash word draws as a command only when Claude Code lists that exact name: another case or an alias draws as an ordinary prompt', async ($, on) => {
  world(on, { filterChat: '0', commands: ['review', 'resume'] })
  for (const [index, text] of ['/Review the branch', '/continue'].entries()) {
    const mounted = await $.ui.mount(row(text, { kind: 'composer' }, `row-${index}`))
    expect([await textsOf(mounted), (await mounted.find({ type: 'Text', text }))?.props.dimColor]).toEqual([['❯', text], undefined])
    await mounted.unmount()
  }
})

test('the command list is asked for once per load, only for a slash row the mod draws, and again as a main-loop turn starts, which redraws when the list changed', async ($, on) => {
  const w: World = { filterChat: '0', commands: [] }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const peer = await $.ui.mount(row('/review it', { kind: 'peer' }, 'peer', { name: 'bob' }))
  const plain = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(seen.lists).toBe(0)
  const first = await $.ui.mount(row('/filter-chat on', { kind: 'composer' }, 'first'))
  const second = await $.ui.mount(row('/filter-chat off', { kind: 'composer' }, 'second'))
  expect([seen.lists, await textsOf(first), await textsOf(second)]).toEqual([1, ['❯', '/filter-chat on'], ['❯', '/filter-chat off']])
  await $.turn.start({ text: 'go on', turnId: 'turn-1' })
  expect([seen.lists, seen.invalidations]).toEqual([2, 0])
  w.commands = ['filter-chat']
  await $.turn.start({ text: 'go on', turnId: 'turn-2' })
  await first.redraw()
  expect([seen.lists, seen.invalidations, await textsOf(first)]).toEqual([3, 1, ['❯', '/filter-chat', 'on']])
  await peer.unmount()
  await plain.unmount()
  await first.unmount()
  await second.unmount()
})

test('a prompt longer than the 10000 characters Claude Code draws in full keeps the engine drawing, and one of 10000 draws in the you ink', async ($, on) => {
  world(on, { filterChat: '0' })
  const long = await $.ui.mount(row('a'.repeat(10001), { kind: 'composer' }, 'long'))
  const full = await $.ui.mount(row('a'.repeat(10000), { kind: 'composer' }, 'full'))
  const drawn = (texts: (string | undefined)[]) => texts.map(text => text === undefined || text.length <= 20 ? text : `${text.length} characters`)
  expect([drawn(await textsOf(long)), drawn(await textsOf(full))]).toEqual([['engine prompt'], ['❯', '10000 characters']])
  await long.unmount()
  await full.unmount()
})

test('with the you ink set to success, the composer row draws in success', { options: { youInk: 'success' } }, async ($, on) => {
  world(on, { filterChat: '0' })
  const plain = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect([(await plain.find({ type: 'Text', text: '❯' }))?.props.color, (await plain.find({ type: 'Text', text: 'Read the notes' }))?.props.color]).toEqual(['success', 'success'])
  await plain.unmount()
})

test('with filter chat off and the setting unset, a peer, a sent message, a task notification, a teammate, hook feedback, an unstamped row and a bridge row keep the engine drawing', async ($, on) => {
  const seen = world(on, { filterChat: '0' })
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
  ['the session file sets it to 1', { session: 'CS_PROMPT_INK_DISABLE=1\n', filterChat: '0' }],
  ['this machine\'s file sets it to 1', { machine: 'CS_PROMPT_INK_DISABLE=1\n', filterChat: '0' }],
  ['the environment pins it to 1', { pin: '1', filterChat: '0' }],
  ['the session file sets it to 1 and the launch named no cs', { session: 'CS_PROMPT_INK_DISABLE=1\n', filterChat: '0', noBin: true }],
] as const) test(`with filter chat off and ${name}, a composer row keeps the engine drawing, and no process starts`, async ($, on) => {
  const seen = world(on, w)
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['engine prompt'])
  expect(seen.runs).toEqual([])
  await mounted.unmount()
})

for (const [name, w] of [
  ['the session file\'s 0 outranks this machine\'s 1', { session: 'CS_PROMPT_INK_DISABLE=0\n', machine: 'CS_PROMPT_INK_DISABLE=1\n', filterChat: '0' }],
  ['an environment pin of 0 outranks the session file\'s 1', { session: 'CS_PROMPT_INK_DISABLE=1\n', pin: '0', filterChat: '0' }],
] as const) test(`as cs resolves a setting, ${name}: a composer row draws in the you ink`, async ($, on) => {
  world(on, w)
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  await mounted.unmount()
})

test('a prompt typed right after a change in the /cs pane draws from the switch the load last read until its turn starts, then redraws in the new one', async ($, on) => {
  const w: World = { filterChat: '0' }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const earlier = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'earlier'))
  w.session = 'CS_PROMPT_INK_DISABLE=1\n'
  const typed = await $.ui.mount(row('Now the tests', { kind: 'composer' }, 'typed'))
  expect(await textsOf(typed)).toEqual(['❯', 'Now the tests'])
  await $.turn.start({ text: 'Now the tests', turnId: 'turn-1' })
  await typed.redraw()
  await earlier.redraw()
  expect([seen.invalidations, await textsOf(typed), await textsOf(earlier)]).toEqual([1, ['engine prompt'], ['engine prompt']])
  await earlier.unmount()
  await typed.unmount()
})

for (const [name, machine, drawn] of [
  ['this machine\'s file says 1: a composer row keeps the engine drawing', 'CS_PROMPT_INK_DISABLE=1\n', ['engine prompt']],
  ['this machine\'s file says nothing: a composer row draws in the you ink', undefined, ['❯', 'Read the notes']],
] as const) test(`a session settings file that cannot be read reads as empty, as cs reads it, logged once with its path and the error, and ${name}`, async ($, on) => {
  const seen = world(on, { session: { deny: 'EACCES: permission denied' }, machine, filterChat: '0' })
  const first = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'first'))
  const second = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'second'))
  expect([await textsOf(first), await textsOf(second)]).toEqual([drawn, drawn])
  expect(seen.logs).toEqual(['could not read /session/.cs/local/config: cs-filter-chat: $.fs.read: EACCES: permission denied'])
  await first.unmount()
  await second.unmount()
})

test('a machine settings file that stops being readable reads as empty, so the setting falls back to on, logged once across turns, and a file that says 1 again turns it off', async ($, on) => {
  const w: World = { machine: 'CS_PROMPT_INK_DISABLE=1\n', filterChat: '0' }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['engine prompt'])
  w.machine = { deny: 'EACCES: permission denied' }
  await $.turn.start({ text: 'go on', turnId: 'turn-1' })
  await $.turn.start({ text: 'go on', turnId: 'turn-2' })
  await mounted.redraw()
  expect([await textsOf(mounted), seen.invalidations, seen.logs]).toEqual([['❯', 'Read the notes'], 1, ['could not read /home/.config/cs/config: cs-filter-chat: $.fs.read: EACCES: permission denied']])
  w.machine = 'CS_PROMPT_INK_DISABLE=1\n'
  await $.turn.start({ text: 'go on', turnId: 'turn-3' })
  await mounted.redraw()
  expect([await textsOf(mounted), seen.invalidations]).toEqual([['engine prompt'], 2])
  await mounted.unmount()
})

for (const [name, w] of [
  ['in a directory with no .cs/local', { filterChat: '0', noLocal: true }],
  ['in a session cs refuses, whose settings file turns filter chat on', { filterChat: '1', refused: true }],
] as const) test(`${name}, a composer row draws in the you ink, as the prompt ink asks cs nothing`, async ($, on) => {
  const seen = world(on, w)
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  expect(seen.runs.filter(argv => argv[1] !== '-vet-session')).toEqual([])
  await mounted.unmount()
})

test('a first read that fails leaves the prompt in the engine drawing, the next row reads again, and the read that settles redraws the row that failed', async ($, on) => {
  const seen = world(on, { filterChat: '0', failPins: 1 })
  const first = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'first'))
  expect(await textsOf(first)).toEqual(['engine prompt'])
  const second = await $.ui.mount(row('Now the tests', { kind: 'composer' }, 'second'))
  expect(await textsOf(second)).toEqual(['❯', 'Now the tests'])
  await first.redraw()
  expect([seen.invalidations, await textsOf(first), seen.logs]).toEqual([1, ['❯', 'Read the notes'], ['CS_PROMPT_INK_DISABLE not read: cs-filter-chat: $.env.get: the environment could not be read']])
  await first.unmount()
  await second.unmount()
})

test('a first read that fails is followed by the read a main-loop turn makes, which redraws the row that failed', async ($, on) => {
  const seen = world(on, { filterChat: '0', failPins: 1 })
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const first = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'first'))
  expect(await textsOf(first)).toEqual(['engine prompt'])
  await $.turn.start({ text: 'go on', turnId: 'turn-1' })
  await first.redraw()
  expect([seen.invalidations, await textsOf(first), seen.logs]).toEqual([1, ['❯', 'Read the notes'], ['CS_PROMPT_INK_DISABLE not read: cs-filter-chat: $.env.get: the environment could not be read']])
  await first.unmount()
})

test('a main-loop turn that starts while the load\'s first read is still reading reads the files again, and the row waiting on the first read draws from the newer read', async ($, on) => {
  const w: World = { filterChat: '0', hold: hold() }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const mounting = $.ui.mount(row('Read the notes', { kind: 'composer' }, 'first'))
  await w.hold?.reached
  w.session = 'CS_PROMPT_INK_DISABLE=1\n'
  await $.turn.start({ text: 'go on', turnId: 'turn-1' })
  w.hold?.release()
  const first = await mounting
  expect([await textsOf(first), seen.invalidations]).toEqual([['engine prompt'], 0])
  await first.unmount()
})

test('a first read that fails after a turn\'s newer read settled draws from the newer read and redraws nothing', async ($, on) => {
  const w: World = { filterChat: '0', pinHold: hold() }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const turnRead = new Promise<void>(resolve => { w.machineRead = resolve })
  const mounting = $.ui.mount(row('Read the notes', { kind: 'composer' }, 'first'))
  await w.pinHold?.reached
  await $.turn.start({ text: 'go on', turnId: 'turn-1' })
  await turnRead
  for (let tick = 0; tick < 20; tick++) await Promise.resolve()
  w.pinHold?.release()
  const first = await mounting
  expect([await textsOf(first), seen.invalidations]).toEqual([['❯', 'Read the notes'], 0])
  await first.unmount()
})

test('a command list that fails draws the slash row as an ordinary prompt and goes to the debug log; the next slash row asks again, and the list that arrives redraws the row that missed it', async ($, on) => {
  const seen = world(on, { filterChat: '0', commands: ['filter-chat'], failLists: 1 })
  const first = await $.ui.mount(row('/filter-chat on', { kind: 'composer' }, 'first'))
  expect([await textsOf(first), seen.logs]).toEqual([['❯', '/filter-chat on'], ["Claude Code's commands not listed: cs-filter-chat: $.command.list: the commands could not be listed"]])
  const second = await $.ui.mount(row('/filter-chat off', { kind: 'composer' }, 'second'))
  await first.redraw()
  expect([await textsOf(second), seen.invalidations, await textsOf(first)]).toEqual([['❯', '/filter-chat', 'off'], 1, ['❯', '/filter-chat', 'on']])
  await first.unmount()
  await second.unmount()
})

test('a command list that fails is asked for again as a main-loop turn starts, which redraws the row that missed it', async ($, on) => {
  const seen = world(on, { filterChat: '0', commands: ['filter-chat'], failLists: 1 })
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const first = await $.ui.mount(row('/filter-chat on', { kind: 'composer' }, 'first'))
  await $.turn.start({ text: 'go on', turnId: 'turn-1' })
  await first.redraw()
  expect([seen.lists, seen.invalidations, await textsOf(first)]).toEqual([2, 1, ['❯', '/filter-chat', 'on']])
  await first.unmount()
})

test('with filter chat off and the setting unset, a composer row that reports itself expanded keeps the engine drawing', async ($, on) => {
  const seen = world(on, { filterChat: '0' })
  const expanded = { ...row('Read the notes', { kind: 'composer' }, 'expanded'), props: { text: 'Read the notes', origin: { kind: 'composer' }, isExpanded: true } } as const
  const mounted = await $.ui.mount(expanded)
  expect(await textsOf(mounted)).toEqual(['engine prompt'])
  await mounted.unmount()
  expect(seen.engine).toBe(1)
})

test('with filter chat on, a composer row draws as filter chat draws it whatever the setting says', async ($, on) => {
  world(on, { session: 'CS_PROMPT_INK_DISABLE=1\n', filterChat: '1' })
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  const peer = await $.ui.mount(row('Another session finished', { kind: 'peer' }, 'peer', { name: 'bob' }))
  expect(await textsOf(peer)).toEqual([])
  await mounted.unmount()
  await peer.unmount()
})

test('a change in the /cs pane applies by the next prompt: a main-loop turn reads the files again and redraws once when the setting moved, a subagent\'s turn reads nothing, and no turn starts a process', async ($, on) => {
  const w: World = { filterChat: '0' }
  const seen = world(on, w)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  const mounted = await $.ui.mount(row('Read the notes', { kind: 'composer' }, 'plain'))
  expect(await textsOf(mounted)).toEqual(['❯', 'Read the notes'])
  w.session = 'CS_PROMPT_INK_DISABLE=1\n'
  await $.turn.start({ text: 'go on', turnId: 'turn-1', agentId: 'helper' })
  await mounted.redraw()
  expect([seen.invalidations, await textsOf(mounted)]).toEqual([0, ['❯', 'Read the notes']])
  await $.turn.start({ text: 'go on', turnId: 'turn-2' })
  await mounted.redraw()
  expect([seen.invalidations, await textsOf(mounted)]).toEqual([1, ['engine prompt']])
  await $.turn.start({ text: 'again', turnId: 'turn-3' })
  await mounted.redraw()
  expect([seen.invalidations, await textsOf(mounted), seen.runs]).toEqual([1, ['engine prompt'], []])
  await mounted.unmount()
})
