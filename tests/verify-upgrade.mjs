// Run from the candidate repository root. Use clean, separate worktrees.
import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {realpathSync} from 'node:fs'
import {resolve} from 'node:path'
import {release} from 'node:os'

const [candidate, previousPath, ...channels] = process.argv.slice(2)
assert.match(candidate ?? '', /^[a-f0-9]{40}$/, 'Supply the full candidate commit')
assert.ok(previousPath && channels.length && channels.every(c => ['msedge','chrome'].includes(c)),
  'Expected previous checkout root and browser channels')
const previous = realpathSync(previousPath)
const current = realpathSync('.')
const base = '1bd4b7fe824299f95f377af9d148921909bd9248'
assert.notEqual(candidate, base)
function verify(cwd, expected) {
  const git = (...args) => execFileSync('git', args, {cwd,encoding:'utf8'}).trim()
  assert.equal(realpathSync(git('rev-parse','--show-toplevel')),cwd)
  assert.equal(git('rev-parse','HEAD'),expected)
  assert.equal(git('status','--porcelain','--untracked-files=all'),'','Use a clean checkout')
  return git('rev-parse','HEAD:apps/web/src/controller.ts')
}
function check() {
  return {base, candidate, oldController:verify(previous,base), newController:verify(current,candidate)}
}
const sources = check()
for (const channel of channels) {
  console.log(JSON.stringify({...sources,platform:process.platform,os:release(),node:process.version,channel}))
  execFileSync(process.execPath,['tests/browser-upgrade.mjs'],{
    cwd:resolve(current,'apps/web'),stdio:'inherit',
    env:{...process.env,TAUKEI_PREVIOUS_WEB:resolve(previous,'apps/web'),TAUKEI_BROWSER:channel},
  })
  assert.deepEqual(check(),sources)
}
