// ABOUTME: cs-filter-chat's prompt ink switch: the cs setting CS_PROMPT_INK_DISABLE as cs resolves it, from `cs -config list --porcelain` and the environment.
// ABOUTME: One read at a time per load; a UserMessage draw with filter chat off waits for the load's first read, and a main-loop turn's start reads again.
import type { EngineInterface } from 'claude-code'

import { fileSettingsFrom, fileValueOf } from './cs-config'
import { logs } from './words'

type $ = EngineInterface

/** The setting: `1` turns the prompt ink off; unset, or any other value, leaves it on. */
export const PROMPT_INK_KEY = 'CS_PROMPT_INK_DISABLE'
const SETTINGS_TIMEOUT_MS = 8000

export type PromptInk = {
  /** On or off as the last read found it; undefined until a read settles. */
  on?: boolean
  /** The load's first read, which every UserMessage draw awaits until it settles. */
  first?: Promise<boolean>
  /** The read in flight: a read asked for while one runs shares it, so an older answer never lands after a newer one. */
  reading?: Promise<boolean>
  /** A settings file's value as cs last answered it (none when no file sets the key); absent until cs answers. */
  file?: { readonly value: string | undefined }
  /** The last complaint logged; a complaint is logged once until it changes. */
  complaint?: string
}

export function newPromptInk(): PromptInk {
  return {}
}

/** The load's first read, started by whichever caller asks first. */
export function promptInkRecord(ink: PromptInk, $: $): Promise<boolean> {
  return ink.first ??= readPromptInk(ink, $)
}

export function readPromptInk(ink: PromptInk, $: $): Promise<boolean> {
  if (ink.reading === undefined) {
    const reading: Promise<boolean> = refresh(ink, $).finally(() => {
      if (ink.reading === reading) ink.reading = undefined
    })
    ink.reading = reading
  }
  return ink.reading
}

/**
 * Reads the setting as cs-images reads CS_IMAGE_COLUMNS: cs, by the launch's
 * CS_BIN, says whether a settings file's value applies (fileValueOf); else the
 * environment's does, so an export in the shell pins it. A failed or
 * unreadable answer keeps the file value last read, and an environment read
 * that throws keeps the switch as it was; each complaint goes to the debug log
 * once until it changes. A read that moves a switch a read already set
 * redraws, so the rows follow at the next prompt; the first read draws
 * nothing again, as every row waits for it. Never called from a render but
 * through promptInkRecord, whose read finds the switch unset.
 */
async function refresh(ink: PromptInk, $: $): Promise<boolean> {
  let complaint: string | undefined
  try {
    const bin = await $.env.get("CS_BIN")
    if (bin) {
      const listed = await $.process.run([bin, '-config', 'list', '--porcelain'], { timeoutMs: SETTINGS_TIMEOUT_MS })
      const read = listed.exitCode === 0 ? fileSettingsFrom(listed.stdout) : undefined
      if (read === undefined) complaint = logs.settingsExited(listed.exitCode, listed.stderr.trim())
      else if ('unreadable' in read) complaint = logs.settingsUnreadable(read.unreadable)
      else ink.file = { value: fileValueOf(read, PROMPT_INK_KEY) }
    }
  } catch (error) {
    complaint = logs.settingsUnrun(error instanceof Error ? error.message : String(error))
  }
  let on = ink.on ?? true
  const fileValue = ink.file?.value
  if (fileValue !== undefined) {
    on = fileValue !== '1'
  } else {
    try {
      on = (await $.env.get("CS_PROMPT_INK_DISABLE")) !== '1'
    } catch (error) {
      complaint ??= logs.promptInkUnread(error instanceof Error ? error.message : String(error))
    }
  }
  if (complaint !== undefined && complaint !== ink.complaint) await $.ui.log(complaint, { to: 'debug' })
  ink.complaint = complaint
  const was = ink.on
  ink.on = on
  if (was !== undefined && was !== on) await $.ui.invalidate('ui.render')
  return on
}
