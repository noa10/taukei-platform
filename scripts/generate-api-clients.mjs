import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { cpSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const jar = process.argv[2];
const digest = data => createHash('sha256').update(data).digest('hex');
if (!jar || digest(readFileSync(jar)) !== '4da1a7cdb78c3a43b1eab0648891135e8c3547d2eedba0dd69daf377f865f366') {
  throw Error('Provide the OpenAPI Generator CLI 7.15.0 jar as the first argument');
}
const spec = join(root, 'openapi/taukei-v1.json');
if (digest(readFileSync(spec, 'utf8').replaceAll('\r\n', '\n')) !== '314a27053195a488c72307e18dd3bd8a70112ee42a57485df4ec929eccb8f803') {
  throw Error('Review the new contract and update the approved spec digest before regeneration');
}
const temp = mkdtempSync(join(tmpdir(), 'taukei-'));
try {
  const clients = [
    ['typescript-fetch', 'ts', 'npmName=@taukei/api-client-ts,npmVersion=0.1.0', ['src']],
    ['dart-dio', 'dart', 'pubName=taukei_api_client,pubVersion=0.1.0', ['lib', 'pubspec.yaml']],
  ];
  for (const [generator, language, options] of clients) {
    execFileSync('java', ['-jar', jar, 'generate', '-g', generator, '-i', spec,
      '-o', join(temp, language), '--additional-properties', `hideGenerationTimestamp=true,${options}`],
    { stdio: 'inherit' });
  }
  for (const file of readdirSync(temp, { recursive: true })) {
    if (!/\.(dart|ts)$/.test(file)) continue;
    const path = join(temp, file);
    let source = readFileSync(path, 'utf8').replaceAll(/\r\n/g, '\n').replaceAll(/[ \t]+$/gm, '');
    if (file.endsWith('_api.dart')) {
      const jsonImport = "import 'package:built_value/json_object.dart';\n";
      const usesJson = source.includes('JsonObject');
      source = source.replaceAll(jsonImport, (line, offset) =>
        usesJson && offset === source.indexOf(jsonImport) ? line : '');
      if (!source.includes('ApiErrorDto')) {
        source = source.replace("import 'package:taukei_api_client/src/model/api_error_dto.dart';\n", '');
      }
    }
    writeFileSync(path, source.trimEnd() + '\n');
  }
  for (const [, language, , files] of clients) {
    for (const file of files) {
      const target = join(root, `packages/api-client-${language}`, file);
      rmSync(target, { recursive: true, force: true });
      cpSync(join(temp, language, file), target, { recursive: true });
    }
  }
} finally {
  rmSync(temp, { recursive: true, force: true });
}
