# Synthetic checkout clients

These clients target the frozen PR #1 OpenAPI snapshot. Use the installation origin
without `/api/v1` as the base URL. The generated methods include the prefix.
Keep the bearer token server-side for the browser proxy. Reuse the original
checkout ID, body and idempotency key on retry. Reconcile HTTP 409 before
accepting cash again.

Run from the repository root with Node 24 and TypeScript 5.9.3 on PATH.
Start the paired disposable installations and run the root README smoke test
first. The contract test adds one sale per installation on each run.

```sh
npm --prefix packages/api-client-ts run build
node --test tests/contracts/sales.test.mjs
```

## Regeneration

Use Java 21 and the Maven Central artifact
`org.openapitools:openapi-generator-cli:7.15.0`. The root npm dependency
2.25.2 is the wrapper version. The script validates the engine and spec hashes,
replaces generated TypeScript `src` and Dart `lib` and rewrites the Dart manifest.
Run the Dart builder afterwards to recreate the serializers. Use Dart 3.9.4.

```sh
node scripts/generate-api-clients.mjs /path/to/openapi-generator-cli-7.15.0.jar
cd packages/api-client-dart
dart pub get --enforce-lockfile
dart run build_runner build --force-jit
dart analyze
dart compile kernel tool/check.dart -o build-check.dill
dart build-check.dill
git diff --exit-code -- lib pubspec.yaml ../api-client-ts/src
```

Keep this draft provisional until macOS publishes a revised digest for integer
money and quantities, typed errors and null modifier handling. Recheck the workspace
lock with the root manifest owner before integration. The Dart check covers
serialization only. It does not establish device or network recovery.
