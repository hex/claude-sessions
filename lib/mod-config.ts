// ABOUTME: cs's settings as `cs -config list --porcelain` answers them, for a mod that reads one: each key's value and where cs says it comes from.
// ABOUTME: build.sh copies this file into each mod that reads a setting, as hooks/cs-config.ts (a mod imports nothing outside its folder); edit lib/mod-config.ts, never a copy.

/** One record of cs's resolution: the value a reader sees (none for `-`) and where cs says it comes from. */
export type FileSetting = { readonly value: string | undefined; readonly source: string }

const SETTING_SOURCES = new Set(['default', 'machine', 'session', 'shell', 'launch'])

/**
 * The porcelain's records: twelve tab-separated fields, the key first, the
 * value ninth (`-` for none) and its source tenth. A record of any other
 * shape makes the whole answer unreadable.
 */
export function fileSettingsFrom(porcelain: string): Map<string, FileSetting> | { unreadable: string } {
  const settings = new Map<string, FileSetting>()
  for (const line of porcelain.split('\n')) {
    if (line === '') continue
    const fields = line.split('\t')
    const [key, , , , , , , , value, source] = fields
    if (fields.length !== 12 || key === undefined || value === undefined || source === undefined || !SETTING_SOURCES.has(source)) return { unreadable: line }
    settings.set(key, { value: value === '-' ? undefined : value, source })
  }
  return settings
}

/**
 * The value a settings file gave the key (source session or machine). Any
 * other source, or no record, leaves the key to the environment: cs reports
 * an export in the shell, which outranks both files, as the shell's.
 */
export function fileValueOf(settings: ReadonlyMap<string, FileSetting>, key: string): string | undefined {
  const setting = settings.get(key)
  return setting !== undefined && (setting.source === 'session' || setting.source === 'machine') ? setting.value : undefined
}
