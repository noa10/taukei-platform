import { execFileSync } from 'node:child_process';
import { cpSync, mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

if (process.platform === 'win32') {
  throw Error('Contract drift check requires Linux or macOS; Windows native verification uses WINDOWS-NATIVE.md');
}

const root = fileURLToPath(new URL('../../', import.meta.url));
if (!process.argv[2]) throw Error('Pass the pinned generator jar path');
const jar = resolve(process.argv[2]);
const scratch = mkdtempSync(join(tmpdir(), 'taukei-drift-'));
const spec = 'openapi/taukei-v1.json';
const generator = 'scripts/generate-api-clients.mjs';
const dart = 'packages/api-client-dart';
const options = { cwd: root, stdio: 'inherit' };

function compare(path) {
  const text = base => readFileSync(join(base, path), 'utf8').replaceAll('\r\n', '\n');
  if (text(root) !== text(scratch)) throw Error(`Contract drift in ${path}`);
}

try {
  cpSync(join(root, generator), join(scratch, generator));
  execFileSync('pnpm', ['openapi'], {
    ...options, env: { ...process.env, OPENAPI_OUTPUT: join(scratch, spec) },
  });
  compare(spec);
  execFileSync(process.execPath, [join(scratch, generator), jar], options);
  compare(`${dart}/pubspec.yaml`);
  cpSync(join(root, dart, 'pubspec.lock'), join(scratch, dart, 'pubspec.lock'));
  const sdk = { ...options, cwd: join(scratch, dart) };
  execFileSync('dart', ['pub', 'get', '--enforce-lockfile'], sdk);
  execFileSync('dart', ['run', 'build_runner', 'build', '--force-jit'], sdk);
  for (const directory of ['packages/api-client-ts/src', `${dart}/lib`]) {
    const files = new Set();
    for (const base of [root, scratch]) {
      const folder = join(base, directory);
      for (const entry of readdirSync(folder, { recursive: true, withFileTypes: true })) {
        if (entry.isFile()) files.add(relative(folder, join(entry.parentPath, entry.name)));
      }
    }
    for (const file of files) compare(join(directory, file));
  }
  console.log('NestJS export, TypeScript, Dart and serializers match');
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
