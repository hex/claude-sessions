// ABOUTME: Exercises cs-images rendering and decode failures through the engine kit.
// ABOUTME: Keeps picture conversion responses deterministic without a terminal.
import { expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'
import type { Engine } from 'claude-code/testing'

async function startSession($: Engine, on: On) {
  on('session.start', (_$, e) => ({ cwd: e.cwd }))
  await $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
}

function mountPicture($: Engine, path: string) {
  return $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 14, rows: 40 }, props: { text: `![owl](${path})`, isFirstOfReply: true } })
}

function engineReply(on: On, prose?: Array<{ text: string; isFirstOfReply: boolean }>) {
  on('ui.render', { component: 'AssistantMessage' }, ($, e) => {
    prose?.push({ text: e.props.text, isFirstOfReply: e.props.isFirstOfReply })
    const { Text } = $.ui.resolve(e)
    return <Text>{e.props.text}</Text>
  })
}

test('with drawImages off, an image line stays with the engine', { options: { drawImages: false } }, async ($, on) => {
  engineReply(on)
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/off.png')
  expect((await ui.find({ type: 'Text' }))?.text).toBe('![owl](/tmp/off.png)')
  await ui.unmount()
})

test('a picture sips cannot read says why and keeps the line', async ($, on) => {
  mock.env(on, {})
  on('fs.stat', () => ({ value: { kind: 'file', size: 1, mtimeMs: 1, isLink: false } }))
  on('process.run', (_$, e) => ({ value: { exitCode: e.argv.includes('--version') || e.argv[0] === 'find' ? 0 : 1, stdout: '', stderr: 'no such format', isStdoutTruncated: false, isStderrTruncated: false } }))
  await startSession($, on)

  const ui = await $.ui.mount({
    plugin: 'cs-images',
    component: 'AssistantMessage',
    surface: 'terminal',
    props: { text: '![owl](/tmp/owl.png)', isFirstOfReply: true },
  })

  const row = await ui.find({ type: 'Text', text: /cannot draw/ })
  expect(row?.text).toBe('cs-images cannot draw ![owl](/tmp/owl.png): sips cannot convert it: no such format')
  expect(await ui.find({ type: 'Link' })).toBeUndefined()
})

// A picture of 8 columns and 1 row needs 64x8 samples: a 24-bit BMP with its 54-byte header.
function solidBmpBase64(width = 64, height = 8): string {
  const size = 54 + Math.ceil(width * 3 / 4) * 4 * Math.abs(height)
  const bmp = new Uint8Array(size)
  const view = new DataView(bmp.buffer)
  view.setUint32(10, 54, true)
  view.setInt32(18, width, true)
  view.setInt32(22, height, true)
  view.setUint16(28, 24, true)
  bmp.fill(0x40, 54)
  return bmp.toBase64()
}

test('a picture whose decode was aborted is decoded again rather than reported', async ($, on) => {
  mock.env(on, {})
  let converts = 0
  on('fs.stat', () => ({ value: { kind: 'file', size: 1, mtimeMs: 2, isLink: false } }))
  on('fs.read', () => ({ value: { base64: solidBmpBase64() } }))
  on('process.run', (_$, e) => {
    if (e.argv[0] === 'rm' || e.argv[0] === 'find' || e.argv.includes('--version')) return { value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
    if (e.argv.includes('-g')) return { value: { exitCode: 0, stdout: 'pixelWidth: 9\npixelHeight: 3\n', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
    if (e.argv.includes('png')) return { value: { exitCode: 1, stdout: '', stderr: 'no png here', isStdoutTruncated: false, isStderrTruncated: false } }
    converts++
    if (converts === 1) throw new Error('$.process.run(sips) aborted')
    return { value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })

  await startSession($, on)
  const ui = await $.ui.mount({
    plugin: 'cs-images',
    component: 'AssistantMessage',
    surface: 'terminal',
    viewport: { columns: 7, rows: 40 },
    props: { text: '![owl](/tmp/aborted.png)', isFirstOfReply: true },
  })

  expect(await ui.find({ type: 'Text', text: /cannot draw/ })).toBeUndefined()
  expect((await ui.find({ type: 'Raster' }))?.props.columns).toBe(8)
  expect(converts).toBe(4)
})

const CS_BIN = '/opt/cs/bin/cs'

// cs's `-config list --porcelain`, cut to the fields the mod reads: the key first, the value ninth and its source tenth.
const columnsRecord = (value: string, source: string) => ['CS_IMAGE_COLUMNS', 'Terminal', 'Picture width (columns)', 'text', '-', '80', 'now', 'applies by your next prompt', value, source, '-', 'The most columns a picture takes.'].join('\t')

function pictureWorld(on: On, options: { sips?: 'nonzero' | 'throws'; png?: 'fails' | 'oversized'; answers?: Array<{ deny?: string }>; rotated?: boolean; tmpdir?: string; probe?: Promise<void>; width?: number; height?: number; directoryReady?: Promise<void>; sweep?: { exitCode: number; stderr: string }; statError?: string; columns?: string; porcelain?: string; settingsReady?: Promise<void>; cs?: { exitCode: number; stderr: string } | { throws: string }; columnsError?: string; open?: { exitCode: number; stderr: string } } = {}) {
  const w = { logs: [] as string[], runs: [] as string[][], blits: [] as string[], invalidations: [] as string[], sizeReads: 0, mtimeMs: 1 }
  const clock = mock.clock(on)
  let directoryStarted = () => {}
  const directoryAsked = new Promise<void>(resolve => { directoryStarted = resolve })
  on('env.get', async (_$, e) => {
    if (e.name === 'CS_IMAGE_COLUMNS') {
      if (options.columnsError !== undefined) throw new Error(options.columnsError)
      return { value: options.columns }
    }
    if (e.name === 'CS_BIN') return { value: options.porcelain === undefined ? undefined : CS_BIN }
    if (e.name !== 'TMPDIR') throw new Error(`unexpected environment read: ${e.name}`)
    directoryStarted()
    await options.directoryReady
    return { value: options.tmpdir }
  })
  on('fs.stat', () => {
    if (options.statError !== undefined) throw new Error(options.statError)
    return { value: { kind: 'file', size: 1, mtimeMs: w.mtimeMs, isLink: false } }
  })
  on('fs.read', (_$, e) => {
    if (!e.path.endsWith('.bmp')) return { value: { base64: options.png === 'oversized' ? 'A'.repeat(2796204)
      : 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aRZkAAAAASUVORK5CYII=' } }
    const conversion = w.runs.find(argv => argv[argv.indexOf('--out') + 1] === e.path)
    if (conversion === undefined) throw new Error(`no conversion wrote ${e.path}`)
    const z = conversion.indexOf('-z')
    if (z < 0) {
      const width = options.rotated ? 480 : options.width ?? 512
      const height = options.rotated ? 640 : options.height ?? 512
      if (54 + Math.ceil(width * 3 / 4) * 4 * height > 4 * 1024 * 1024) throw new Error('fs.read: file exceeds 4 MiB')
      return { value: { base64: options.rotated ? solidBmpBase64(480, -640) : solidBmpBase64(options.width ?? 512, options.height ?? 512) } }
    }
    const rows = Number(conversion[z + 1]), columns = Number(conversion[z + 2])
    const from = conversion[conversion.indexOf('--out') - 1]
    return { value: { base64: options.rotated && from === '/tmp/rotated.jpg'
      ? solidBmpBase64(rows, -columns) : solidBmpBase64(columns, -rows) } }
  })
  on('process.run', async (_$, e) => {
    w.runs.push([...e.argv])
    if (e.argv[0] === CS_BIN) {
      const { porcelain, cs } = options
      await options.settingsReady
      if (cs !== undefined && 'throws' in cs) throw new Error(cs.throws)
      return { value: { exitCode: cs?.exitCode ?? 0, stdout: cs === undefined ? porcelain ?? '' : '', stderr: cs?.stderr ?? '', isStdoutTruncated: false, isStderrTruncated: false } }
    }
    if (e.argv[0] === 'open' && options.open !== undefined) return { value: { ...options.open, stdout: '', isStdoutTruncated: false, isStderrTruncated: false } }
    if (e.argv[0] === 'find' && options.sweep !== undefined) return { value: { ...options.sweep, stdout: '', isStdoutTruncated: false, isStderrTruncated: false } }
    if (e.argv.includes('--version')) {
      await options.probe
      if (options.sips === 'throws') throw new Error('sips is absent')
      if (options.sips === 'nonzero') return { value: { exitCode: 127, stdout: '', stderr: 'sips not found', isStdoutTruncated: false, isStderrTruncated: false } }
    }
    if (e.argv.includes('png') && options.png === 'fails') return { value: { exitCode: 1, stdout: '', stderr: 'png conversion failed', isStdoutTruncated: false, isStderrTruncated: false } }
    if (e.argv.includes('-g')) {
      w.sizeReads++
      const normalized = e.argv[e.argv.length - 1]?.endsWith('.bmp')
      const width = options.rotated ? normalized ? 480 : 640 : options.width ?? 512
      const height = options.rotated ? normalized ? 640 : 480 : options.height ?? 512
      return { value: { exitCode: 0, stdout: `pixelWidth: ${width}\npixelHeight: ${height}\n`, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
    }
    return { value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  on('ui.log', (_$, e) => { w.logs.push(e.text); return { value: undefined } })
  on('ui.blit', (_$, e) => { w.blits.push(e.key); return { value: options.answers?.[w.blits.length - 1] ?? {} } })
  on('ui.invalidate', (_$, e, next) => { w.invalidations.push(e.event); return next(e) })
  return { w, clock, directoryAsked }
}

test('widths 120 and 121 share one displayed-size read above the 80-column cap', async ($, on) => {
  const { w } = pictureWorld(on)
  await startSession($, on)
  for (const columns of [120, 121]) {
    const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns, rows: 40 }, props: { text: '![owl](/tmp/capped.png)', isFirstOfReply: true } })
    expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(80)
    await ui.unmount()
  }
  expect(w.sizeReads).toBe(1)
})

test('different drawing widths below the cap decode separately', async ($, on) => {
  const { w } = pictureWorld(on)
  await startSession($, on)
  const drawn: unknown[] = []
  for (const columns of [26, 36]) {
    const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns, rows: 40 }, props: { text: '![owl](/tmp/below-cap.png)', isFirstOfReply: true } })
    drawn.push((await ui.find({ type: 'Image' }))?.props.columns)
    await ui.unmount()
  }
  expect(drawn).toEqual([20, 30])
  expect(w.sizeReads).toBe(2)
})

test('a rejected file stat still draws the picture', async ($, on) => {
  pictureWorld(on, { statError: 'stat permission denied' })
  engineReply(on)
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/stat-rejected.png')
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await ui.unmount()
})

test('images keep their alt text and use one space for an empty alt', async ($, on) => {
  pictureWorld(on)
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 14, rows: 40 }, props: { text: '![night owl](/tmp/named-alt.png)\n![](/tmp/empty-alt.png)', isFirstOfReply: true } })
  expect((await ui.findAll({ type: 'Image' })).map(image => image.props.alt)).toEqual(['night owl', ' '])
  await ui.unmount()
})

test('the first prose part keeps the reply bullet after an opening picture', async ($, on) => {
  pictureWorld(on)
  const prose: Array<{ text: string; isFirstOfReply: boolean }> = []
  engineReply(on, prose)
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 14, rows: 40 }, props: { text: '![owl](/tmp/bullet.png)\nFirst prose.\n![owl](/tmp/bullet-again.png)\nMore prose.', isFirstOfReply: true } })
  expect(prose).toEqual([{ text: 'First prose.', isFirstOfReply: true }, { text: 'More prose.', isFirstOfReply: false }])
  await ui.unmount()
})

test('a successful sips probe redraws a reply rendered while the probe was pending', async ($, on) => {
  const options: { sips?: 'nonzero'; probe?: Promise<void> } = { sips: 'nonzero' }
  const { w, clock } = pictureWorld(on, options)
  engineReply(on)
  await startSession($, on)
  delete options.sips
  let release = () => {}
  options.probe = new Promise<void>(resolve => { release = resolve })
  const starting = $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
  await clock.settle()
  const ui = await mountPicture($, '/tmp/pending-probe.png')
  expect((await ui.find({ type: 'Text' }))?.text).toBe('![owl](/tmp/pending-probe.png)')
  release()
  await starting
  expect(w.invalidations).toEqual(['ui.render'])
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await ui.unmount()
})

for (const pixels of [true, false]) {
  test(`a rotated photo keeps displayed proportions as ${pixels ? 'pixels' : 'cells'}`, async ($, on) => {
    const { w } = pictureWorld(on, { rotated: true, ...(pixels ? {} : { png: 'fails' }) })
    await startSession($, on)
    const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 80, rows: 40 }, props: { text: '![photo](/tmp/rotated.jpg)', isFirstOfReply: true } })
    const picture = await ui.find({ type: pixels ? 'Image' : 'Raster' })
    expect({ columns: picture?.props.columns, rows: picture?.props.rows }).toEqual({ columns: 60, rows: 40 })
    if (pixels) {
      const upright = w.runs.find(argv => argv.includes('bmp') && !argv.includes('-z'))
      const png = w.runs.find(argv => argv.includes('png'))
      if (upright === undefined || png === undefined) throw new Error('missing upright bitmap or png conversion')
      expect(png[png.indexOf('--out') - 1]).toBe(upright[upright.indexOf('--out') + 1])
    }
    await ui.unmount()
  })
}

for (const ratio of [0, 9]) {
  test(`cellHeightRatio ${String(ratio)} draws at 2 and logs its value once`, { options: { cellHeightRatio: ratio } }, async ($, on) => {
    const { w } = pictureWorld(on)
    await startSession($, on)
    const ui = await mountPicture($, `/tmp/ratio-${String(ratio)}.png`)
    expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
    await ui.redraw()
    expect(w.logs).toEqual([`cellHeightRatio ${String(ratio)} is not a finite number from 1 to 5; using 2`])
    await ui.unmount()
  })
}

for (const availability of ['nonzero', 'throws'] as const) {
  test(`an unavailable sips (${availability}) leaves image lines as text and turns that do not read CS_IMAGE_COLUMNS`, async ($, on) => {
    const { w, clock } = pictureWorld(on, { sips: availability, porcelain: `${columnsRecord('40', 'session')}\n` })
    engineReply(on)
    on('turn.start', (_$, e) => ({ turnId: e.turnId }))
    await startSession($, on)
    const ui = await mountPicture($, `/tmp/absent-${availability}.png`)
    expect((await ui.find({ type: 'Text' }))?.text).toBe(`![owl](/tmp/absent-${availability}.png)`)
    await ui.redraw()
    await startTurn($, clock, 'turn-1')
    await startTurn($, clock, 'turn-2')
    expect(w.runs.map(argv => argv.join(' ')).sort()).toEqual([`${CS_BIN} -config list --porcelain`, 'sips --version'])
    await ui.unmount()
  })
}

test('prose before and after a picture stays in display order', async ($, on) => {
  pictureWorld(on)
  engineReply(on)
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 14, rows: 40 }, props: { text: 'Before.\n![owl](/tmp/prose-order.png)\nAfter.', isFirstOfReply: true } })
  const leaves = (await ui.findAll({})).filter(node => (node.type === 'Text' && node.props.color !== 'suggestion') || node.type === 'Image' || node.type === 'Button')
  expect(leaves.map(node => node.type === 'Image' ? 'picture' : node.type === 'Button' ? 'button' : node.text)).toEqual(['Before.', 'picture', 'button', 'After.'])
  await ui.unmount()
})

test('a redraw reuses a decode until the picture mtime changes', async ($, on) => {
  const { w } = pictureWorld(on)
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/mtime.png')
  expect(w.sizeReads).toBe(1)
  await ui.redraw()
  expect(w.sizeReads).toBe(1)
  w.mtimeMs = 2
  await ui.redraw()
  expect(w.sizeReads).toBe(2)
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await ui.unmount()
})

test('a refused blit invalidates the mounted drawing', async ($, on) => {
  const { w, clock } = pictureWorld(on, { answers: [{ deny: 'the Image draws its alt here: x' }] })
  await startSession($, on)
  expect(w.invalidations).toEqual(['ui.render'])
  const ui = await mountPicture($, '/tmp/invalidate.png')
  await clock.advance(100)
  await clock.settle()
  expect(w.invalidations).toEqual(['ui.render', 'ui.render'])
  expect((await ui.find({ type: 'Raster' }))?.props.rows).toBe(4)
  await ui.unmount()
})

test('exhausted terminal asks end in cells and stop asking', async ($, on) => {
  const { w, clock } = pictureWorld(on, { answers: Array.from({ length: 20 }, () => ({ deny: 'not mounted' })) })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/exhausted.png')
  for (let ask = 1; ask <= 20; ask++) {
    await clock.advance(100)
    await clock.settle()
    if (ask === 19) expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  }
  expect(w.blits).toEqual(Array.from({ length: 20 }, () => 'picture-0'))
  expect(w.logs).toEqual(['pixels ask-again: not mounted'])
  await ui.redraw()
  expect((await ui.find({ type: 'Raster' }))?.props.rows).toBe(4)
  await clock.advance(100)
  await clock.settle()
  expect(w.blits.length).toBe(20)
  await ui.unmount()
})

test('a non-terminal reply goes to next unchanged without decoding', async ($, on) => {
  const { w } = pictureWorld(on)
  const prose: Array<{ text: string; isFirstOfReply: boolean }> = []
  engineReply(on, prose)
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'mobile', props: { text: '![owl](/tmp/mobile.png)', isFirstOfReply: true } })
  expect(prose).toEqual([{ text: '![owl](/tmp/mobile.png)', isFirstOfReply: true }])
  expect(w.sizeReads).toBe(0)
  expect((await ui.find({ type: 'Text' }))?.text).toBe('![owl](/tmp/mobile.png)')
  await ui.unmount()
})

test('sips -z receives sample rows before sample columns', async ($, on) => {
  const { w } = pictureWorld(on, { png: 'fails' })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/sample-order.png')
  expect(w.runs.filter(argv => argv.includes('-z')).map(argv => argv.slice(argv.indexOf('-z'), argv.indexOf('-z') + 3))).toEqual([['-z', '32', '64']])
  expect((await ui.find({ type: 'Raster' }))?.props.rows).toBe(4)
  await ui.unmount()
})

test('sips -Z is passed only above an 800-pixel longest edge', async ($, on) => {
  const options = { width: 799, height: 400 }
  const { w } = pictureWorld(on, options)
  await startSession($, on)
  for (const width of [799, 800, 801]) {
    options.width = width
    const ui = await mountPicture($, `/tmp/edge-${width}.png`)
    expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(8)
    await ui.unmount()
  }
  expect(w.runs.filter(argv => argv.includes('png')).map(argv => argv.includes('-Z') ? argv.slice(argv.indexOf('-Z'), argv.indexOf('-Z') + 2) : [])).toEqual([[], [], ['-Z', '800']])
})

test('a wider CS_IMAGE_COLUMNS keeps the pixel picture at 800 pixels on its longest edge', async ($, on) => {
  const { w } = pictureWorld(on, { columns: '120', width: 2000, height: 1000 })
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 160, rows: 60 }, props: { text: '![owl](/tmp/wide-setting.png)', isFirstOfReply: true } })
  const image = await ui.find({ type: 'Image' })
  expect({ columns: image?.props.columns, rows: image?.props.rows }).toEqual({ columns: 120, rows: 30 })
  expect(w.runs.filter(argv => argv.includes('png')).map(argv => argv.slice(argv.indexOf('-Z'), argv.indexOf('-Z') + 2))).toEqual([['-Z', '800']])
  await ui.unmount()
})

test('a photo with an unscaled bitmap above the engine read limit still draws', async ($, on) => {
  pictureWorld(on, { width: 2000, height: 1000 })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/large-photo.jpg')
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(2)
  await ui.unmount()
})

test('conversion waits for the per-user temp directory before rendering', async ($, on) => {
  const options: { sips?: 'nonzero'; tmpdir: string; directoryReady?: Promise<void> } = { sips: 'nonzero', tmpdir: '/private/tmp/image-user' }
  const { directoryAsked } = pictureWorld(on, options)
  engineReply(on)
  await startSession($, on)
  delete options.sips
  let release = () => {}
  options.directoryReady = new Promise<void>(resolve => { release = resolve })
  const starting = $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
  await directoryAsked
  const ui = await mountPicture($, '/tmp/directory-pending.png')
  const pendingText = (await ui.find({ type: 'Text' }))?.text
  release()
  await starting
  expect(pendingText).toBe('![owl](/tmp/directory-pending.png)')
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await ui.unmount()
})

test('session start probes sips once and removes only stale cs-images temp files', async ($, on) => {
  const { w } = pictureWorld(on)
  await startSession($, on)
  expect(w.runs).toEqual([
    ['sips', '--version'],
    ['find', '/tmp/', '-maxdepth', '1', '-type', 'f', '-name', 'cs-images-tmp-*', '-mmin', '+60', '-delete'],
  ])
  const ui = await mountPicture($, '/tmp/present.png')
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await ui.redraw()
  expect(w.runs.filter(argv => argv.includes('--version'))).toEqual([['sips', '--version']])
  await ui.unmount()
})

test('a failed temp sweep logs its exit and stderr and leaves drawing on', async ($, on) => {
  const { w } = pictureWorld(on, { sweep: { exitCode: 1, stderr: 'Permission denied' } })
  engineReply(on)
  await startSession($, on)
  expect(w.logs).toEqual(['temp sweep exited 1: "Permission denied"'])
  const ui = await mountPicture($, '/tmp/failed-sweep.png')
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  expect(w.logs).toEqual(['temp sweep exited 1: "Permission denied"'])
  await ui.unmount()
})

test('conversion and stale-file cleanup use the per-user temp directory', async ($, on) => {
  const { w } = pictureWorld(on, { tmpdir: '/private/tmp/image user' })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/private.png')
  expect(w.runs.filter(argv => argv[0] === 'find')).toEqual([
    ['find', '/private/tmp/image user/', '-maxdepth', '1', '-type', 'f', '-name', 'cs-images-tmp-*', '-mmin', '+60', '-delete'],
  ])
  const files = w.runs.filter(argv => argv.includes('--out')).map(argv => argv[argv.indexOf('--out') + 1]?.replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/, '<uuid>'))
  expect(files).toEqual(['/private/tmp/image user/cs-images-tmp-<uuid>.bmp', '/private/tmp/image user/cs-images-tmp-<uuid>.png'])
  await ui.unmount()
})

test('an alt-only blit denial turns the next drawing into cells', async ($, on) => {
  const { w, clock } = pictureWorld(on, { answers: [{ deny: 'the Image draws its alt here: x' }] })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/denied.png')
  expect({ imageRows: (await ui.find({ type: 'Image' }))?.props.rows }).toEqual({ imageRows: 4 })
  await clock.advance(99)
  expect(w.blits).toEqual([])
  await clock.advance(1)
  await clock.settle()
  expect(w.blits).toEqual(['picture-0'])
  expect(w.logs).toEqual(['pixels refused: the Image draws its alt here: x'])
  await ui.redraw()
  expect({ rasterRows: (await ui.find({ type: 'Raster' }))?.props.rows }).toEqual({ rasterRows: 4 })
  expect(await ui.find({ type: 'Image' })).toBeUndefined()
  await ui.unmount()
})

test('an accepted blit keeps pixels on subsequent drawings', async ($, on) => {
  const { w, clock } = pictureWorld(on, { answers: [{}] })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/accepted.png')
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await clock.advance(100)
  await clock.settle()
  expect(w.blits).toEqual(['picture-0'])
  expect(w.logs).toEqual(['pixels drawn: drawn'])
  await ui.redraw({ text: '![owl](/tmp/accepted-again.png)', isFirstOfReply: true })
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  expect(await ui.find({ type: 'Raster' })).toBeUndefined()
  await clock.advance(100)
  expect(w.blits).toEqual(['picture-0'])
  await ui.unmount()
})

test('a not-mounted blit retries and then accepts pixels', async ($, on) => {
  const { w, clock } = pictureWorld(on, { answers: [{ deny: 'not mounted' }, {}] })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/retry.png')
  await clock.advance(100)
  await clock.settle()
  expect(w.blits).toEqual(['picture-0'])
  expect(w.logs).toEqual([])
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await clock.advance(100)
  await clock.settle()
  expect(w.blits).toEqual(['picture-0', 'picture-0'])
  expect(w.logs).toEqual(['pixels drawn: drawn'])
  await ui.redraw()
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  expect(await ui.find({ type: 'Raster' })).toBeUndefined()
  await ui.unmount()
})

for (const png of ['fails', 'oversized'] as const) {
  test(`a png that ${png} draws cells without a blit`, async ($, on) => {
    const { w, clock } = pictureWorld(on, { png })
    await startSession($, on)
    const ui = await mountPicture($, `/tmp/png-${png}.png`)
    expect((await ui.find({ type: 'Raster' }))?.props.rows).toBe(4)
    expect(await ui.find({ type: 'Image' })).toBeUndefined()
    await clock.advance(200)
    await clock.settle()
    expect(w.blits).toEqual([])
    expect(w.runs.filter(argv => argv.includes('png')).length).toBe(1)
    expect(w.runs.filter(argv => argv.includes('bmp')).length).toBe(3)
    expect(w.runs.filter(argv => argv[0] === 'rm').length).toBe(4)
    await ui.unmount()
  })
}

test('a drawn picture sits a line below the text above it, with a blue open-image button under it that opens its file', async ($, on) => {
  const { w } = pictureWorld(on)
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/owl#1.png')
  const button = await ui.find({ type: 'Button' })
  expect({ key: button?.props.key, label: button?.props.label, text: button?.text }).toEqual({ key: 'open-image-0', label: '▣ open image', text: '▣ open image' })
  expect((await ui.findAll({ type: 'Text' })).filter(node => node.props.color === 'suggestion').map(node => node.text)).toEqual(['▣ open image'])
  const picture = (await ui.findAll({ type: 'Box' })).find(node => node.props.marginTop !== undefined)
  expect(picture?.props.marginTop).toBe(1)
  const leaves = (await ui.findAll({})).filter(node => node.type === 'Image' || node.type === 'Button')
  expect(leaves.map(node => node.type)).toEqual(['Image', 'Button'])
  expect(await ui.find({ type: 'Link' })).toBeUndefined()
  await ui.press({ key: 'open-image-0' })
  expect(w.runs.filter(argv => argv[0] === 'open')).toEqual([['open', '/tmp/owl#1.png']])
  await ui.press({ key: 'open-image-0' })
  expect(w.runs.filter(argv => argv[0] === 'open').length).toBe(2)
  await ui.unmount()
})

test('a picture drawn in cells has the same button under it', async ($, on) => {
  const { w } = pictureWorld(on, { png: 'fails' })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/cells-owl.png')
  const leaves = (await ui.findAll({})).filter(node => node.type === 'Raster' || node.type === 'Button')
  expect(leaves.map(node => node.type === 'Button' ? node.props.key : node.type)).toEqual(['Raster', 'open-image-0'])
  await ui.press({ key: 'open-image-0' })
  expect(w.runs.filter(argv => argv[0] === 'open')).toEqual([['open', '/tmp/cells-owl.png']])
  await ui.unmount()
})

test('an open that fails says why in the transcript', async ($, on) => {
  const { w } = pictureWorld(on, { open: { exitCode: 1, stderr: 'The file /tmp/gone.png does not exist.\n' } })
  await startSession($, on)
  const ui = await mountPicture($, '/tmp/gone.png')
  await ui.press({ key: 'open-image-0' })
  expect(w.logs.filter(line => line.startsWith('cannot open'))).toEqual(['cannot open /tmp/gone.png: open exited 1: The file /tmp/gone.png does not exist.'])
  await ui.unmount()
})

test('CS_IMAGE_COLUMNS from the environment sets the most columns a picture takes', async ($, on) => {
  pictureWorld(on, { columns: '30' })
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 120, rows: 40 }, props: { text: '![owl](/tmp/env-columns.png)', isFirstOfReply: true } })
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(30)
  await ui.unmount()
})

for (const [source, value, columns] of [['machine', '40', 40], ['session', '40', 40], ['shell', '30', 30]] as const) {
  test(`a CS_IMAGE_COLUMNS cs reports from ${source} draws ${columns} columns`, async ($, on) => {
    const { w } = pictureWorld(on, { columns: '30', porcelain: `${columnsRecord(value, source)}\n` })
    await startSession($, on)
    const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 120, rows: 40 }, props: { text: `![owl](/tmp/${source}-columns.png)`, isFirstOfReply: true } })
    expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(columns)
    expect(w.runs.filter(argv => argv[0] === CS_BIN)).toEqual([[CS_BIN, '-config', 'list', '--porcelain']])
    await ui.unmount()
  })
}

test('a CS_IMAGE_COLUMNS outside 8 to 180 draws 80 columns and logs once', async ($, on) => {
  const { w } = pictureWorld(on, { columns: '7' })
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 120, rows: 40 }, props: { text: '![owl](/tmp/bad-columns.png)', isFirstOfReply: true } })
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(80)
  await ui.redraw()
  expect(w.logs).toEqual(['CS_IMAGE_COLUMNS is a whole number from 8 to 180; got 7; using 80'])
  await ui.unmount()
})

test('a main-loop turn rereads CS_IMAGE_COLUMNS and redraws a picture whose cap moved', async ($, on) => {
  const options = { columns: '30' }
  const { w, clock } = pictureWorld(on, options)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  await startSession($, on)
  const ui = await $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns: 120, rows: 40 }, props: { text: '![owl](/tmp/turn-columns.png)', isFirstOfReply: true } })
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(30)
  await $.turn.start({ text: 'same', turnId: 'turn-1' })
  await clock.settle()
  expect(w.invalidations).toEqual(['ui.render'])
  options.columns = '50'
  await $.turn.start({ text: 'wider', turnId: 'turn-2' })
  await clock.settle()
  expect(w.invalidations).toEqual(['ui.render', 'ui.render'])
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(50)
  await ui.unmount()
})

type WorldOptions = NonNullable<Parameters<typeof pictureWorld>[1]>

function mountWide($: Engine, path: string, columns = 120) {
  return $.ui.mount({ plugin: 'cs-images', component: 'AssistantMessage', surface: 'terminal', viewport: { columns, rows: 60 }, props: { text: `![owl](${path})`, isFirstOfReply: true } })
}

async function drawnSize(ui: Awaited<ReturnType<Engine['ui']['mount']>>, type: 'Image' | 'Raster' = 'Image') {
  const picture = await ui.find({ type })
  return { columns: picture?.props.columns, rows: picture?.props.rows }
}

async function startTurn($: Engine, clock: ReturnType<typeof mock.clock>, turnId: string, agentId?: string) {
  await $.turn.start({ text: 'go on', turnId, ...(agentId === undefined ? {} : { agentId }) })
  await clock.settle()
}

test('session start probes sips while cs is still answering for CS_IMAGE_COLUMNS', async ($, on) => {
  let release = () => {}
  const { w, clock } = pictureWorld(on, { porcelain: `${columnsRecord('40', 'session')}\n`, settingsReady: new Promise<void>(resolve => { release = resolve }) })
  on('session.start', (_$, e) => ({ cwd: e.cwd }))
  const starting = $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
  await clock.settle()
  expect(w.runs.map(argv => argv.join(' ')).sort()).toEqual([`${CS_BIN} -config list --porcelain`, 'find /tmp/ -maxdepth 1 -type f -name cs-images-tmp-* -mmin +60 -delete', 'sips --version'])
  release()
  await starting
  const ui = await mountWide($, '/tmp/probe-beside-settings.png')
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(40)
  await ui.unmount()
})

for (const failure of ['exits', 'throws'] as const) {
  test(`a cs settings read that ${failure} keeps the last CS_IMAGE_COLUMNS and logs once`, async ($, on) => {
    const options: WorldOptions = { columns: '30', porcelain: `${columnsRecord('40', 'session')}\n` }
    const { w, clock } = pictureWorld(on, options)
    on('turn.start', (_$, e) => ({ turnId: e.turnId }))
    await startSession($, on)
    const ui = await mountWide($, `/tmp/kept-${failure}.png`)
    expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(40)
    options.cs = failure === 'exits' ? { exitCode: 1, stderr: 'config unreadable\n' } : { throws: 'cs went away' }
    await startTurn($, clock, 'turn-1')
    await startTurn($, clock, 'turn-2')
    expect(w.runs.filter(argv => argv[0] === CS_BIN).length).toBe(3)
    expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(40)
    expect(w.logs).toEqual([failure === 'exits' ? 'cs -config list exited 1: "config unreadable"' : 'cs -config list did not run: no implementation for process.run'])
    await ui.unmount()
  })
}

test('a cs read that exits nonzero and an environment read that throws each log once and keep the width', async ($, on) => {
  const options: WorldOptions = { columns: '30', porcelain: `${columnsRecord('-', 'default')}\n` }
  const { w, clock } = pictureWorld(on, options)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  await startSession($, on)
  const ui = await mountWide($, '/tmp/environment-unread.png')
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(30)
  options.cs = { exitCode: 1, stderr: 'config unreadable\n' }
  options.columnsError = 'environment gone'
  await startTurn($, clock, 'turn-1')
  await startTurn($, clock, 'turn-2')
  expect(w.runs.filter(argv => argv[0] === CS_BIN).length).toBe(3)
  expect(w.logs).toEqual(['cs -config list exited 1: "config unreadable"', 'CS_IMAGE_COLUMNS unread from the environment: no implementation for env.get'])
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(30)
  await ui.unmount()
})

test('a CS_IMAGE_COLUMNS cs reports as unset leaves the width to the environment', async ($, on) => {
  pictureWorld(on, { columns: '30', porcelain: `${columnsRecord('-', 'default')}\n` })
  await startSession($, on)
  const ui = await mountWide($, '/tmp/unset-in-cs.png')
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(30)
  await ui.unmount()
})

test('a turn that starts while cs is still answering waits on that read rather than starting another', async ($, on) => {
  const options: WorldOptions = { columns: '30', porcelain: `${columnsRecord('40', 'session')}\n` }
  const { w, clock } = pictureWorld(on, options)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  await startSession($, on)
  const ui = await mountWide($, '/tmp/one-read.png')
  let release = () => {}
  options.settingsReady = new Promise<void>(resolve => { release = resolve })
  options.porcelain = `${columnsRecord('50', 'session')}\n`
  await startTurn($, clock, 'turn-1')
  await startTurn($, clock, 'turn-2')
  expect(w.runs.filter(argv => argv[0] === CS_BIN).length).toBe(2)
  release()
  await clock.settle()
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(50)
  delete options.settingsReady
  options.porcelain = `${columnsRecord('60', 'session')}\n`
  await startTurn($, clock, 'turn-3')
  expect(w.runs.filter(argv => argv[0] === CS_BIN).length).toBe(3)
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(60)
  await ui.unmount()
})

test('a new session reads CS_IMAGE_COLUMNS for itself and drops the answer to a read from before it', async ($, on) => {
  const options: WorldOptions = { columns: '30', porcelain: `${columnsRecord('40', 'session')}\n` }
  const { w, clock } = pictureWorld(on, options)
  const csRuns = () => w.runs.filter(argv => argv[0] === CS_BIN).length
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  await startSession($, on)
  let releaseEarlier = () => {}
  options.settingsReady = new Promise<void>(resolve => { releaseEarlier = resolve })
  await startTurn($, clock, 'turn-1')
  expect(csRuns()).toBe(2)
  delete options.settingsReady
  options.porcelain = `${columnsRecord('50', 'session')}\n`
  const starting = $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
  await clock.settle()
  expect(csRuns()).toBe(3)
  await starting
  let releaseLater = () => {}
  options.settingsReady = new Promise<void>(resolve => { releaseLater = resolve })
  options.porcelain = `${columnsRecord('60', 'session')}\n`
  await startTurn($, clock, 'turn-2')
  expect(csRuns()).toBe(4)
  releaseEarlier()
  await clock.settle()
  const ui = await mountWide($, '/tmp/new-session-read.png')
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(50)
  await startTurn($, clock, 'turn-3')
  expect(csRuns()).toBe(4)
  releaseLater()
  await clock.settle()
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(60)
  await ui.unmount()
})

test('a picture whose row cap moved with CS_IMAGE_COLUMNS decodes again at the same width', async ($, on) => {
  const options: WorldOptions = { columns: '80', width: 512, height: 1024 }
  const { clock } = pictureWorld(on, options)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  await startSession($, on)
  const ui = await mountWide($, '/tmp/row-cap.png', 60)
  expect(await drawnSize(ui)).toEqual({ columns: 40, rows: 40 })
  options.columns = '120'
  await startTurn($, clock, 'turn-1')
  expect(await drawnSize(ui)).toEqual({ columns: 54, rows: 54 })
  await ui.unmount()
})

for (const pixels of [true, false]) {
  test(`a tall picture takes half CS_IMAGE_COLUMNS in rows as ${pixels ? 'pixels' : 'cells'}`, async ($, on) => {
    pictureWorld(on, { columns: '30', width: 512, height: 1024, ...(pixels ? {} : { png: 'fails' as const }) })
    await startSession($, on)
    const ui = await mountWide($, `/tmp/tall-${pixels ? 'pixels' : 'cells'}.png`)
    expect(await drawnSize(ui, pixels ? 'Image' : 'Raster')).toEqual({ columns: 15, rows: 15 })
    await ui.unmount()
  })
}

test('a main-loop turn while the sips probe still runs rereads CS_IMAGE_COLUMNS', async ($, on) => {
  let release = () => {}
  const options: WorldOptions = { columns: '30', porcelain: `${columnsRecord('40', 'session')}\n`, probe: new Promise<void>(resolve => { release = resolve }) }
  const { w, clock } = pictureWorld(on, options)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  on('session.start', (_$, e) => ({ cwd: e.cwd }))
  const starting = $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
  await clock.settle()
  options.porcelain = `${columnsRecord('50', 'session')}\n`
  await startTurn($, clock, 'turn-1')
  expect(w.runs.filter(argv => argv[0] === CS_BIN).length).toBe(2)
  release()
  await starting
  const ui = await mountWide($, '/tmp/turn-during-probe.png')
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(50)
  await ui.unmount()
})

test('a session start from before the current session leaves drawing on when its sips probe fails late', async ($, on) => {
  let release = () => {}
  const options: WorldOptions = { probe: new Promise<void>(resolve => { release = resolve }) }
  const { clock } = pictureWorld(on, options)
  on('session.start', (_$, e) => ({ cwd: e.cwd }))
  const earlier = $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
  await clock.settle()
  delete options.probe
  await $.session.start({ cwd: '/work', surface: 'terminal', isInteractive: true })
  options.sips = 'nonzero'
  release()
  await earlier
  const ui = await mountPicture($, '/tmp/late-probe.png')
  expect((await ui.find({ type: 'Image' }))?.props.rows).toBe(4)
  await ui.unmount()
})

test('a subagent turn does not reread CS_IMAGE_COLUMNS', async ($, on) => {
  const options: WorldOptions = { columns: '30', porcelain: `${columnsRecord('-', 'default')}\n` }
  const { w, clock } = pictureWorld(on, options)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  await startSession($, on)
  const ui = await mountWide($, '/tmp/subagent-turn.png')
  options.columns = '50'
  await startTurn($, clock, 'turn-sub', 'agent-1')
  expect(w.runs.filter(argv => argv[0] === CS_BIN).length).toBe(1)
  expect(w.invalidations).toEqual(['ui.render'])
  expect((await ui.find({ type: 'Image' }))?.props.columns).toBe(30)
  await ui.unmount()
})

test('each main-loop turn rereads a CS_IMAGE_COLUMNS outside 8 to 180 and logs each value once', async ($, on) => {
  const options: WorldOptions = { columns: '7' }
  const { w, clock } = pictureWorld(on, options)
  on('turn.start', (_$, e) => ({ turnId: e.turnId }))
  await startSession($, on)
  await startTurn($, clock, 'turn-1')
  await startTurn($, clock, 'turn-2')
  options.columns = '181'
  await startTurn($, clock, 'turn-3')
  await startTurn($, clock, 'turn-4')
  expect(w.logs).toEqual([
    'CS_IMAGE_COLUMNS is a whole number from 8 to 180; got 7; using 80',
    'CS_IMAGE_COLUMNS is a whole number from 8 to 180; got 181; using 80',
  ])
})

test('a picture with a path of 2100 characters has the button, which opens that path', async ($, on) => {
  const { w } = pictureWorld(on)
  const path = `/tmp/${'a'.repeat(2100)}.png`
  await startSession($, on)
  const ui = await mountPicture($, path)
  await ui.press({ key: 'open-image-0' })
  expect(w.runs.filter(argv => argv[0] === 'open')).toEqual([['open', path]])
  await ui.unmount()
})
