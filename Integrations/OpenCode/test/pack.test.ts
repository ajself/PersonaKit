import { expect, test } from 'bun:test'
import { mkdtempSync, readdirSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')

test('stagedPackageResolvesBothEntrypoints', async () => {
  const proc = Bun.spawn(['bun', 'scripts/pack.ts'], { cwd: root, stdout: 'pipe', stderr: 'pipe' })
  const [out, err, code] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text(), proc.exited])
  expect(code, err).toBe(0)
  const [report] = JSON.parse(out) as [{ files: { path: string }[] }]
  const files = report.files.map((file) => file.path)

  // Every entrypoint the package declares ships.
  expect(files).toContain('Integrations/OpenCode/src/server.ts')
  expect(files).toContain('Integrations/OpenCode/src/tui.tsx')
  const staged = JSON.parse(await Bun.file(join(root, '.stage/package.json')).text()) as { exports: Record<string, string> }
  // `.` is the entry OpenCode's v2 loader resolves (the bare package name); v1 reads `./server` and `./tui`.
  expect(staged.exports).toEqual({
    '.': './Integrations/OpenCode/src/server.ts',
    './server': './Integrations/OpenCode/src/server.ts',
    './tui': './Integrations/OpenCode/src/tui.tsx',
  })
  expect(files).toContain('Integrations/OpenCode/src/tui/spawnRunner.ts')
  expect(files).toContain('Integrations/ClaudeCode/hooks/lib/runner.ts')
  expect(files).toContain('Integrations/ClaudeCode/types/index.d.ts')
  expect(files).toContain('package.json')
  expect(files.filter((path) => /(^|\/)(test|node_modules)\//.test(path))).toEqual([])
}, 60_000)

const run = async (cmd: string[], cwd: string) => {
  const proc = Bun.spawn(cmd, { cwd, stdout: 'pipe', stderr: 'pipe' })
  const [out, err, code] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text(), proc.exited])
  expect(code, err).toBe(0)
  return out
}

const filesUnder = (dir: string) =>
  readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => relative(dir, join(entry.parentPath, entry.name)))
    .sort()

// `make opencode-stage` lays out what PersonaKit.pkg ships and `make opencode-install` copies; it must be the file set
// `scripts/pack.ts` stages, with the same entrypoints. Only package.json differs: the stage keeps it whole.
test('opencodeStageMatchesPackStage', async () => {
  const stageRoot = mkdtempSync(join(tmpdir(), 'personakit-opencode-stage-'))
  try {
    await run(['make', '--no-print-directory', 'opencode-stage', `PKG_STAGE_ROOT=${stageRoot}`], join(root, '..', '..'))
    await run(['bun', 'scripts/pack.ts'], root)
    const share = join(stageRoot, 'usr/local/share/personakit/opencode')
    const plugin = join(share, 'plugin')

    expect(filesUnder(share)).toContain('install.sh')
    expect(filesUnder(plugin)).toEqual(filesUnder(join(root, '.stage')))
    const exportsOf = async (dir: string) =>
      (JSON.parse(await Bun.file(join(dir, 'package.json')).text()) as { exports: Record<string, string> }).exports
    expect(await exportsOf(plugin)).toEqual(await exportsOf(join(root, '.stage')))
  } finally {
    rmSync(stageRoot, { recursive: true, force: true })
  }
}, 60_000)
