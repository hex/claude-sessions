// ABOUTME: cs-filter-chat's prompt ink switch: the cs setting CS_PROMPT_INK_DISABLE as cs resolves it, from the environment and the settings files, with no process.
// ABOUTME: Read once per load (a UserMessage draw with filter chat off waits for it) and again at each main-loop turn's start; a read that moves it redraws.
import type { EngineInterface } from 'claude-code'

import { fileFlag, machineConfigPath } from './session'
import type { Load } from './session'
import { CONFIG_FILE } from './settings'

type $ = EngineInterface

/** The setting: `1` turns the prompt ink off; unset, `0` or any other value leaves it on. */
export const PROMPT_INK_KEY = 'CS_PROMPT_INK_DISABLE'

export type PromptInk = {
  /** On or off as the last read found it; undefined until a read settles. */
  on?: boolean
  /** The load's first read, which every UserMessage draw with filter chat off awaits until it settles. */
  first?: Promise<boolean>
  /** The read in flight: a read asked for while one runs shares it, so an older answer never lands after a newer one. */
  reading?: Promise<boolean>
}

export function newPromptInk(): PromptInk {
  return {}
}

/** The load's first read, started by whichever caller asks first. */
export function promptInkRecord(ink: PromptInk, load: Load, $: $): Promise<boolean> {
  return ink.first ??= readPromptInk(ink, load, $)
}

export function readPromptInk(ink: PromptInk, load: Load, $: $): Promise<boolean> {
  if (ink.reading === undefined) {
    const reading: Promise<boolean> = refresh(ink, load, $).finally(() => {
      if (ink.reading === reading) ink.reading = undefined
    })
    ink.reading = reading
  }
  return ink.reading
}

/**
 * Reads the setting and applies it to the switch. A file that cannot be read
 * leaves the switch as the last read found it, and off before any read found
 * it, so a failure never draws the ink a file may have turned off. A read
 * that moves a switch a read already set redraws, so the rows follow at the
 * next prompt; the first read draws nothing again, as every row waits for it.
 */
async function refresh(ink: PromptInk, load: Load, $: $): Promise<boolean> {
  const disabled = await promptInkDisabled(load, $)
  const on = disabled === 'unreadable' ? ink.on ?? false : !disabled
  const was = ink.on
  ink.on = on
  if (was !== undefined && was !== on) await $.ui.invalidate('ui.render')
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
 *   a file that cannot be read before one says  unreadable: the caller keeps what it had
 */
async function promptInkDisabled(load: Load, $: $): Promise<boolean | 'unreadable'> {
  const pin = await $.env.get("CS_PROMPT_INK_DISABLE")
  if (pin) return pin === '1'
  const cwd = await $.session.cwd()
  const session = await fileFlag(load, $, `${cwd}/${CONFIG_FILE}`, PROMPT_INK_KEY)
  if (session !== undefined) return session
  const machine = await machineConfigPath($)
  return machine === undefined ? false : await fileFlag(load, $, machine, PROMPT_INK_KEY) ?? false
}
