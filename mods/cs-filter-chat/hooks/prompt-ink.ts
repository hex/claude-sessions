// ABOUTME: cs-filter-chat's prompt ink switch: the cs setting CS_PROMPT_INK_DISABLE as cs resolves it, from the environment and the settings files, with no process.
// ABOUTME: Read once per load (a UserMessage draw with filter chat off waits for it) and again at each main-loop turn's start; a read that moves it redraws.
import type { EngineInterface } from 'claude-code'

import { fileFlag, machineConfigPath } from './session'
import type { Load } from './session'
import { CONFIG_FILE } from './settings'
import { logs } from './words'

type $ = EngineInterface

/** The setting: `1` turns the prompt ink off; unset, `0` or any other value leaves it on. */
export const PROMPT_INK_KEY = 'CS_PROMPT_INK_DISABLE'

export type PromptInk = {
  /** On or off as the newest read found it; undefined until a read settles. */
  on?: boolean
  /** The read every UserMessage draw with filter chat off awaits until a read settles; cleared when it fails, so the next draw reads again. */
  first?: Promise<boolean>
  /** How many reads have started: a read that settles after a newer one started answers with the newer one, so an older answer never lands after a newer one. */
  started: number
  /** The read whose answer `on` holds (0: none): a read whose newer read fails applies its own answer only when no read newer than it has applied one. */
  applied: number
  /** The newest read started. */
  newest?: Promise<boolean>
  /** A draw found no switch, as its read failed, and kept Claude Code's drawing: the first read that settles redraws. */
  missed: boolean
}

export function newPromptInk(): PromptInk {
  return { started: 0, applied: 0, missed: false }
}

/**
 * The switch a draw uses: the newest read's, else the load's first read,
 * started by whichever caller asks first. A first read that fails answers
 * what a newer read found, else off, so the draw keeps Claude Code's drawing;
 * it goes to the debug log, the next draw reads again, and the read that
 * settles redraws the draws that missed.
 */
export async function promptInkRecord(ink: PromptInk, load: Load, $: $): Promise<boolean> {
  if (ink.on !== undefined) return ink.on
  const first = ink.first ??= readPromptInk(ink, load, $)
  try {
    return await first
  } catch (error) {
    if (ink.on !== undefined) return ink.on
    ink.missed = true
    if (ink.first === first) {
      ink.first = undefined
      await $.ui.log(logs.promptInkNotRead(error instanceof Error ? error.message : String(error)), { to: 'debug' })
    }
    return false
  }
}

/** Reads the setting again, as a main-loop turn's start asks: a read in flight does not stand in for it, as the files may have changed since it started. */
export function readPromptInk(ink: PromptInk, load: Load, $: $): Promise<boolean> {
  const read = refresh(ink, load, $, ++ink.started)
  ink.newest = read
  return read
}

/**
 * Reads the setting and applies it to the switch, unless a newer read has
 * started, whose answer it takes. When that newer read fails, this read's
 * answer is the newest that succeeded: it applies, unless a read newer than
 * this one applied first. A read that moves a switch a read already set
 * redraws, so the rows follow at the next prompt; the first read to settle
 * redraws only when a draw missed it, as every other row waits for it.
 */
async function refresh(ink: PromptInk, load: Load, $: $, read: number): Promise<boolean> {
  const on = !await promptInkDisabled(load, $)
  const newer = read === ink.started ? undefined : ink.newest
  if (newer === undefined) return apply(ink, $, read, on)
  try {
    return await newer
  } catch {
    if (read > ink.applied) return apply(ink, $, read, on)
    if (ink.on === undefined) throw new Error(`prompt ink read ${read} found read ${ink.applied} applied and no switch set`)
    return ink.on
  }
}

async function apply(ink: PromptInk, $: $, read: number, on: boolean): Promise<boolean> {
  const was = ink.on
  ink.on = on
  ink.applied = read
  const redraw = was === undefined ? ink.missed : was !== on
  ink.missed = false
  if (redraw) await $.ui.invalidate('ui.render')
  return on
}

/**
 * The setting as cs resolves it, read as session.readFilterChat reads
 * CS_FILTER_CHAT: cs's loader fills a settings file's value into its own
 * shell unexported, so a value in this process's environment is the shell's
 * pin.
 *
 *   CS_PROMPT_INK_DISABLE in the environment   it pins the value: off only at 1
 *   else this session's file                    session.fileFlag
 *   else this machine's file                    session.fileFlag
 *   neither says                                on (the default)
 *   a file that cannot be read                  says nothing, as cs reads it (session.fileFlag)
 */
async function promptInkDisabled(load: Load, $: $): Promise<boolean> {
  const pin = await $.env.get("CS_PROMPT_INK_DISABLE")
  if (pin) return pin === '1'
  const cwd = await $.session.cwd()
  const session = await fileFlag(load, $, `${cwd}/${CONFIG_FILE}`, PROMPT_INK_KEY)
  if (session !== undefined) return session
  const machine = await machineConfigPath($)
  return machine === undefined ? false : await fileFlag(load, $, machine, PROMPT_INK_KEY) ?? false
}
