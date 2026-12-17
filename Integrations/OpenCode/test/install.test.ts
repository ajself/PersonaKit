import { afterAll, beforeAll, expect, test } from 'bun:test'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative } from 'node:path'
import { fileURLToPath } from 'node:url'

// Runs scripts/install.sh as `make opencode-stage` lays it out, the copy PersonaKit.pkg ships and
// `make opencode-install` runs. Every run gets an environment of its own, with HOME and the cache under a scratch
// folder and a logging `opencode` first on PATH, so no real OpenCode config or cache is read or written.
const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..')
const scratch = mkdtempSync(join(tmpdir(), 'personakit-install-'))
const script = join(scratch, 'stage/usr/local/share/personakit/opencode/install.sh')
const plugin = join(scratch, 'stage/usr/local/share/personakit/opencode/plugin')
const shims = join(scratch, 'bin')
const calls = join(scratch, 'opencode-calls.log')

const filesUnder = (dir: string) =>
  readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => relative(dir, join(entry.parentPath, entry.name)))
    .sort()

const shim = (name: string, body: string) => {
  writeFileSync(join(shims, name), `#!/bin/sh\n${body}\n`)
  chmodSync(join(shims, name), 0o755)
}

beforeAll(async () => {
  const proc = Bun.spawn(['make', '--no-print-directory', 'opencode-stage', `PKG_STAGE_ROOT=${join(scratch, 'stage')}`], {
    cwd: repoRoot,
    stdout: 'pipe',
    stderr: 'pipe',
  })
  const [err, code] = await Promise.all([new Response(proc.stderr).text(), proc.exited])
  expect(code, err).toBe(0)
  mkdirSync(shims)
  shim('opencode', `echo "$*" >> '${calls}'`)
})

afterAll(() => rmSync(scratch, { recursive: true, force: true }))

/** Runs the staged script with exactly `env` (plus a PATH of the shims, then the system tools) and what it logged. */
const install = async (env: Record<string, string>, path = `${shims}:/usr/bin:/bin`) => {
  rmSync(calls, { force: true })
  const proc = Bun.spawn([script], { env: { PATH: path, ...env }, stdout: 'pipe', stderr: 'pipe' })
  const [out, err, code] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text(), proc.exited])
  return { out, err, code, calls: existsSync(calls) ? readFileSync(calls, 'utf8') : '' }
}

test('installs the staged plugin into the cache and registers its exact file spec', async () => {
  const cache = join(scratch, 'cache-a')
  const result = await install({ XDG_CACHE_HOME: cache, HOME: join(scratch, 'home-a') })
  const dest = join(cache, 'opencode/personakit/plugin')

  expect(result.code, result.err).toBe(0)
  expect(filesUnder(dest)).toEqual(filesUnder(plugin))
  expect(result.calls).toBe(`plugin -g --force file://${dest}\n`)
  expect(result.out).toContain(`Installed the PersonaKit OpenCode plugin to ${dest}.`)
})

test('installs again over an earlier install', async () => {
  const cache = join(scratch, 'cache-b')
  const dest = join(cache, 'opencode/personakit/plugin')
  mkdirSync(dest, { recursive: true })
  writeFileSync(join(dest, 'stale.ts'), 'stale')

  const result = await install({ XDG_CACHE_HOME: cache })
  expect(result.code, result.err).toBe(0)
  expect(filesUnder(dest)).toEqual(filesUnder(plugin))
})

test('falls back to HOME/.cache and drops trailing slashes from the cache directory', async () => {
  const home = join(scratch, 'home-c')
  const fromHome = await install({ HOME: home })
  expect(fromHome.code, fromHome.err).toBe(0)
  expect(fromHome.calls).toBe(`plugin -g --force file://${home}/.cache/opencode/personakit/plugin\n`)

  const cache = join(scratch, 'cache-c')
  const slashed = await install({ XDG_CACHE_HOME: `${cache}//` })
  expect(slashed.code, slashed.err).toBe(0)
  expect(slashed.calls).toBe(`plugin -g --force file://${cache}/opencode/personakit/plugin\n`)
})

const refusals: [string, Record<string, string>, string][] = [
  ['a relative cache directory', { XDG_CACHE_HOME: 'cache' }, 'is not an absolute path'],
  ['a cache directory with ..', { XDG_CACHE_HOME: `${scratch}/x/../cache` }, "without '//', '.' or '..'"],
  ['a cache directory with //', { XDG_CACHE_HOME: `${scratch}//cache` }, "without '//', '.' or '..'"],
  ['a cache directory with a space', { XDG_CACHE_HOME: `${scratch}/with space` }, 'may hold only letters, digits'],
  ['neither XDG_CACHE_HOME nor HOME', {}, 'neither XDG_CACHE_HOME nor HOME is set'],
]

for (const [name, env, message] of refusals) {
  test(`refuses ${name} before writing anything`, async () => {
    const result = await install(env)
    expect(result.code).not.toBe(0)
    expect(result.err).toContain(message)
    expect(result.calls).toBe('')
  })
}

test('refuses to run as root', async () => {
  const rootShims = join(scratch, 'root-bin')
  mkdirSync(rootShims, { recursive: true })
  writeFileSync(join(rootShims, 'id'), '#!/bin/sh\necho 0\n')
  chmodSync(join(rootShims, 'id'), 0o755)
  const cache = join(scratch, 'cache-root')

  const result = await install({ XDG_CACHE_HOME: cache }, `${rootShims}:${shims}:/usr/bin:/bin`)
  expect(result.code).not.toBe(0)
  expect(result.err).toContain('not as root')
  expect(result.calls).toBe('')
  expect(existsSync(cache)).toBe(false)
})

test('refuses when opencode is not on PATH', async () => {
  const result = await install({ XDG_CACHE_HOME: join(scratch, 'cache-none') }, '/usr/bin:/bin')
  expect(result.code).not.toBe(0)
  expect(result.err).toContain('opencode is not on PATH')
})
