# Synthetic checkout clients

These clients target the frozen PR #1 OpenAPI snapshot. Use the installation origin
without `/api/v1` as the base URL. The generated methods include the prefix.
Keep the bearer token server-side for the browser proxy. Reuse the original
checkout ID, body and idempotency key on retry. Reconcile HTTP 409 before
accepting cash again.

Run from the repository root with Node 24, pnpm 10.33.2, TypeScript 5.9.3,
Java 21 and Dart 3.9.4 on PATH. Install locked workspace dependencies first.
Start the paired disposable installations and run the root README smoke test
first. The contract test adds one sale per installation on each run and retires
its settled and one unused key through the owner-only database function; no
extra sale is created.

```sh
npm --prefix packages/api-client-ts run build
node --test tests/contracts/sales.test.mjs
(cd packages/api-client-dart && dart pub get --enforce-lockfile)
dart packages/api-client-dart/tool/http_check.dart
```

Each HTTP suite adds a sale to each site. Both call `scripts/site.mjs` for
synthetic credentials. For parallel fixtures set `TAUKEI_PORT_A` and
`TAUKEI_PORT_B` to their loopback ports and select the matching token mode
supported by that backend checkout. Never pass credentials as arguments.

Run `node tests/contracts/check-drift.mjs /path/to/openapi-generator-cli-7.15.0.jar`
to compare a fresh NestJS export, SDKs and Dart serializers with the working tree.
This includes untracked files under both generated source directories. It builds
the API and contracts, then uses temporary storage for the new spec and clients.
This drift check is POSIX-only (Linux or macOS with `pnpm` and `dart` on `PATH`):
on Windows it exits with an error instead of resolving the `pnpm` and `dart`
shell shims. Windows native verification is covered by `WINDOWS-NATIVE.md`.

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

The current digest targets MAC-003 at `8f3f38284acab579bc6638ed89b4954490e5517b`.
Recheck the workspace lock with the root manifest owner before integration.
The HTTP suites verify concurrent replay, lookup, isolated credentials and typed
conflicts. Physical device restarts and browser recovery require separate tests.
