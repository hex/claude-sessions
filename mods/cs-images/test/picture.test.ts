// ABOUTME: Checks cs-images reply parsing, cell proportions, glyph colours and terminal answers.
// ABOUTME: Uses exact expected picture shapes and packed colour values.
import { expect, test } from 'claude-code/testing'

import { bestGlyphCells, cellHeightRatioFor, fileUrlFor, gridFor, fileColumnsFrom, imageColumnsFor, openImageHrefFor, pixelAnswer, replyParts, topDownRgbFromBmp } from '../hooks/picture'

test('a line inside a code fence stays text', () => {
  const reply = 'Write it like this:\n```\n![owl](/tmp/owl.png)\n```\nDone.'
  expect(replyParts(reply)).toEqual([{ kind: 'text', body: reply }])
})

test('a fence closes only on its own mark, at least as long, with no trailing text', () => {
  const cases = [
    { open: '````', close: '```', closes: false },
    { open: '```', close: '~~~', closes: false },
    { open: '```', close: '``` trailing', closes: false },
    { open: '```', close: '```', closes: true },
    { open: '````', close: '`````', closes: true },
    { open: '~~~', close: '~~~~', closes: true },
    { open: '```', close: '```   ', closes: true },
  ]
  for (const entry of cases) {
    const quoted = `${entry.open}\n![inside](/tmp/inside.png)\n${entry.close}`
    const line = '![outside](/tmp/outside.png)'
    const reply = `${quoted}\n${line}`
    expect(replyParts(reply)).toEqual(entry.closes
      ? [{ kind: 'text', body: quoted }, { kind: 'image', alt: 'outside', path: '/tmp/outside.png', line }]
      : [{ kind: 'text', body: reply }])
  }
})

test('only an absolute path to a picture file is drawn', () => {
  for (const line of ['![a](pics/owl.png)', '![a](https://example.com/owl.png)', '![a](/tmp/notes.txt)', '![a](/tmp/script.sh)', 'See ![a](/tmp/owl.png) here']) {
    expect(replyParts(line)).toEqual([{ kind: 'text', body: line }])
  }
  expect(replyParts('![a](/tmp/Owl.HEIC)')).toEqual([{ kind: 'image', alt: 'a', path: '/tmp/Owl.HEIC', line: '![a](/tmp/Owl.HEIC)' }])
})

test('an image line accepts trailing spaces but refuses trailing prose', () => {
  const padded = '![padded](/tmp/padded.png)   '
  expect(replyParts(padded)).toEqual([{ kind: 'image', alt: 'padded', path: '/tmp/padded.png', line: padded }])
  const prose = '![padded](/tmp/padded.png) trailing prose'
  expect(replyParts(prose)).toEqual([{ kind: 'text', body: prose }])
})

test('the grid keeps the picture\'s proportions in cells three times as tall as wide', () => {
  expect(gridFor(512, 512, 200, 3, 60)).toEqual({ columns: 60, rows: 20 })
  expect(gridFor(512, 512, 30, 3, 60)).toEqual({ columns: 30, rows: 10 })
  expect(gridFor(100, 1000, 200, 3, 60)).toEqual({ columns: 9, rows: 30 })
  expect(gridFor(2000, 100, 200, 3, 60)).toEqual({ columns: 60, rows: 1 })
})

test('the grid uses the configured cell height ratio', () => {
  expect(gridFor(512, 512, 200, 2, 60)).toEqual({ columns: 60, rows: 30 })
  expect(gridFor(512, 512, 200, 3, 60)).toEqual({ columns: 60, rows: 20 })
  expect(gridFor(100, 1000, 200, 2, 60)).toEqual({ columns: 6, rows: 30 })
})

test('the most rows are half the most columns, rounded down', () => {
  expect(gridFor(512, 512, 200, 2, 80)).toEqual({ columns: 80, rows: 40 })
  expect(gridFor(100, 1000, 200, 2, 80)).toEqual({ columns: 8, rows: 40 })
  expect(gridFor(512, 512, 200, 2, 81)).toEqual({ columns: 80, rows: 40 })
  expect(gridFor(512, 512, 200, 2, 180)).toEqual({ columns: 180, rows: 90 })
  expect(gridFor(512, 512, 200, 2, 8)).toEqual({ columns: 8, rows: 4 })
})

test('the image column setting is a whole number from 8 to 180, else 80 with the reason', () => {
  for (const [raw, columns] of [[undefined, 80], ['', 80], ['  ', 80], ['80', 80], ['8', 8], ['180', 180], [' 120 ', 120], ['060', 60]] as const) {
    expect(imageColumnsFor(raw)).toEqual({ columns, problem: undefined })
  }
  for (const raw of ['7', '0', '181', '1000', '12.5', '-10', 'wide', '1e2']) {
    expect(imageColumnsFor(raw)).toEqual({ columns: 80, problem: `CS_IMAGE_COLUMNS is a whole number from 8 to 180; got ${raw}; using 80` })
  }
})

// One record of `cs -config list --porcelain`: the key first, the value ninth and its source tenth.
const record = (key: string, value: string, source: string) => [key, 'Group', 'Label', 'text', '-', '80', 'now', 'by your next prompt', value, source, '-', 'What it does.'].join('\t')

test('a settings file\'s CS_IMAGE_COLUMNS comes from cs\'s porcelain; any other source leaves it to the environment', () => {
  const other = record('CS_BAND_BARS', '12', 'machine')
  expect(fileColumnsFrom(`${other}\n${record('CS_IMAGE_COLUMNS', '40', 'session')}\n`)).toEqual({ value: '40' })
  expect(fileColumnsFrom(`${record('CS_IMAGE_COLUMNS', '120', 'machine')}\n`)).toEqual({ value: '120' })
  for (const [value, source] of [['30', 'shell'], ['-', 'default'], ['-', 'machine'], ['-', 'session'], ['90', 'launch']]) {
    expect(fileColumnsFrom(`${record('CS_IMAGE_COLUMNS', value, source)}\n`)).toEqual({ value: undefined })
  }
  expect(fileColumnsFrom(`${other}\n`)).toEqual({ value: undefined })
  expect(fileColumnsFrom('')).toEqual({ value: undefined })
})

test('a porcelain record of any other shape makes the whole answer unreadable', () => {
  const short = ['CS_IMAGE_COLUMNS', 'Terminal', '40', 'session'].join('\t')
  const stranger = record('CS_IMAGE_COLUMNS', '40', 'elsewhere')
  expect(fileColumnsFrom(`${record('CS_IMAGE_COLUMNS', '40', 'session')}\n${short}\n`)).toEqual({ unreadable: short })
  expect(fileColumnsFrom(`${stranger}\n`)).toEqual({ unreadable: stranger })
})

test('invalid cell height ratios use 2, including NaN before config serialization', () => {
  for (const value of [0, 9, NaN, Infinity, -Infinity, '3', null]) {
    expect(cellHeightRatioFor(value)).toBe(2)
    expect(gridFor(512, 512, 200, cellHeightRatioFor(value), 60)).toEqual({ columns: 60, rows: 30 })
  }
  for (const value of [1, 2, 3, 5]) expect(cellHeightRatioFor(value)).toBe(value)
})

test('a picture path becomes a file URL with its slashes kept', () => {
  expect(fileUrlFor('/tmp/owl.png')).toBe('file:///tmp/owl.png')
  expect(fileUrlFor('/Users/someone/Pictures//nested/owl-1_a.b~c.png')).toBe('file:///Users/someone/Pictures//nested/owl-1_a.b~c.png')
})

test('a file URL percent-encodes every byte a terminal or a URL reader would take as syntax', () => {
  expect(fileUrlFor('/tmp/night owl.png')).toBe('file:///tmp/night%20owl.png')
  expect(fileUrlFor('/tmp/a#1?q=2%25&x;y.png')).toBe('file:///tmp/a%231%3Fq%3D2%2525%26x%3By.png')
  expect(fileUrlFor('/tmp/caf\u00e9/\u8c93.png')).toBe('file:///tmp/caf%C3%A9/%E8%B2%93.png')
  expect(fileUrlFor('/tmp/a\u001b]8;;https://example.com\u0007b.png')).toBe('file:///tmp/a%1B%5D8%3B%3Bhttps%3A//example.com%07b.png')
  expect(fileUrlFor('/tmp/\u007f\u009b[\\].png')).toBe('file:///tmp/%7F%C2%9B%5B%5C%5D.png')
})

test('a file URL refuses a path that is not absolute', () => {
  let message: string | undefined
  try {
    fileUrlFor('pics/owl.png')
  } catch (error) {
    message = error instanceof Error ? error.message : String(error)
  }
  expect(message).toBe('fileUrlFor needs an absolute path, got "pics/owl.png"')
})

test('the open-image link is the file URL up to 2048 characters, counted after encoding', () => {
  const name = (letters: number) => `/tmp/${'\u8c93'.repeat(225)}${'a'.repeat(letters)}.png`
  expect(openImageHrefFor(name(7))).toBe(`file:///tmp/${'%E8%B2%93'.repeat(225)}aaaaaaa.png`)
  expect(openImageHrefFor(name(7))?.length).toBe(2048)
  expect(openImageHrefFor(name(8))).toBeUndefined()
  expect(openImageHrefFor('/tmp/owl.png')).toBe('file:///tmp/owl.png')
})

test('a path with a lone surrogate has no open-image link', () => {
  expect(openImageHrefFor('/tmp/\ud800.png')).toBeUndefined()
  expect(openImageHrefFor('/tmp/\udc00x.png')).toBeUndefined()
})

test('the open-image link refuses a path that is not absolute', () => {
  let message: string | undefined
  try {
    openImageHrefFor('pics/owl.png')
  } catch (error) {
    message = error instanceof Error ? error.message : String(error)
  }
  expect(message).toBe('fileUrlFor needs an absolute path, got "pics/owl.png"')
})

function cellWords(paint: (x: number, y: number) => number): number[] {
  const samples = new Uint8Array(8 * 8 * 3)
  for (let y = 0; y < 8; y++) {
    for (let x = 0; x < 8; x++) {
      const at = (y * 8 + x) * 3
      const color = paint(x, y)
      samples[at] = color >> 16
      samples[at + 1] = (color >> 8) & 0xff
      samples[at + 2] = color & 0xff
    }
  }
  return [...new Uint32Array(Uint8Array.fromBase64(bestGlyphCells(samples, 1, 1)).buffer)]
}

test('a cell takes the block glyph that matches its edge, with the two colours on each side', () => {
  expect(cellWords((x) => (x < 2 ? 0xff0000 : 0x0000ff))).toEqual([0x258e, 0xff0000, 0x0000ff])
  expect(cellWords((_x, y) => (y >= 5 ? 0x00ff00 : 0x102030))).toEqual([0x2583, 0x00ff00, 0x102030])
  expect(cellWords((x, y) => ((x < 4) === (y < 4) ? 0x00ff00 : 0x000000))).toEqual([0x259a, 0x00ff00, 0x000000])
})

test('a one-colour cell uses that colour on both sides', () => {
  expect(cellWords(() => 0xabcdef)).toEqual([0x2580, 0xabcdef, 0xabcdef])
})

test('a blit answer says whether this terminal draws pixels', () => {
  expect(pixelAnswer({})).toBe('drawn')
  expect(pixelAnswer({ deny: 'the Image draws its alt here: tmux does not know which terminal is outside it' })).toBe('refused')
  expect(pixelAnswer({ deny: 'tmux holds images back', fix: 'tmux-passthrough' })).toBe('refused')
  expect(pixelAnswer({ deny: 'the terminal has not yet said whether it reads files on this machine; asked now, blit again' })).toBe('ask-again')
  expect(pixelAnswer({ deny: 'nothing of this plugin is mounted there' })).toBe('ask-again')
})

test('BMP rows decode top first with red and blue in their RGB channels', () => {
  for (const height of [2, -2]) {
    const bmp = new Uint8Array(70)
    const header = new DataView(bmp.buffer)
    header.setUint32(10, 54, true)
    header.setInt32(18, 2, true)
    header.setInt32(22, height, true)
    header.setUint16(28, 24, true)
    const red = [0, 0, 255, 0, 0, 255, 0, 0]
    const blue = [255, 0, 0, 255, 0, 0, 0, 0]
    bmp.set(height > 0 ? [...blue, ...red] : [...red, ...blue], 54)
    expect([...topDownRgbFromBmp(bmp, 2, 2)]).toEqual([255, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 255])
  }
})

test('a BMP with a different size or bit depth reports the exact mismatch', () => {
  const cases = [
    { width: 3, height: 2, bits: 24, message: 'unexpected BMP: 3x2, 24 bits, wanted 2x2' },
    { width: 2, height: -3, bits: 24, message: 'unexpected BMP: 2x-3, 24 bits, wanted 2x2' },
    { width: 2, height: 2, bits: 16, message: 'unexpected BMP: 2x2, 16 bits, wanted 2x2' },
  ]
  for (const entry of cases) {
    const bmp = new Uint8Array(70)
    const header = new DataView(bmp.buffer)
    header.setUint32(10, 54, true)
    header.setInt32(18, entry.width, true)
    header.setInt32(22, entry.height, true)
    header.setUint16(28, entry.bits, true)
    let message: string | undefined
    try {
      topDownRgbFromBmp(bmp, 2, 2)
    } catch (error) {
      message = error instanceof Error ? error.message : String(error)
    }
    expect(message).toBe(entry.message)
  }
})
