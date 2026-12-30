# Native gate and composer attempt — 2026-11-17

## Plugin CI

`scripts/ci-plugin.sh` completed successfully using the existing npm cache in offline mode. The TypeScript build passed and all 60 plugin tests passed. Logs are retained in `.build-artifacts/ci-plugin/20261117T170035Z-53385/logs/`.

## Native CI

Both Xcode scheme dependency-resolution steps completed against the repository's pinned local SwiftPM checkouts. The app build stopped while Xcode compiled the `CudaBuild` package plug-in, before compiling app sources:

```text
error: generate-dSYM command failed with exit code 1
error: Operation not permitted
```

The first attempt also could not open its CoreSimulator log under `~/Library/Logs/CoreSimulator/`. After access to that log directory and Xcode's two cache directories was granted, the same dSYM error remained. CoreSimulator services were unavailable in both runs. The final result bundle is `.build-artifacts/ci/20261117T172829Z-55281/results/app-build.xcresult`. No native app, helper, or XCTest pass is claimed. QA-097 remains NOT_RUN because its pass condition requires a hosted GitHub workflow run.

## LM Studio composer

The test used a new, empty chat, the installed local text model, and the repository's short smoke audio fixture. The fixture attached successfully and WhisperBridge was enabled. RAG was turned off to isolate the preprocessing path. The installed `paladinv/whisperbridge` package differs from the current checkout; `lms dev --install` and `lms server start --bind 127.0.0.1` both timed out waiting for the LM Studio daemon. The prompt was entered, but a stale accessibility element prevented Send from being triggered and the LM Studio window then became unavailable. No transformed message or model response was observed. QA-054 remains FAIL; the fixture and prompt were not sent.

## Corpus benchmark

A one-clip smoke manifest and exact reference were prepared with `referencesAdjudicated: false`, so this fixture cannot support an accuracy claim. The available release helper binaries predate protocol v3; the benchmark correctly rejected them. No benchmark score was published. The report format now records the helper's relative path and SHA-256 when a compatible helper is available.

## Project persistence regression iteration

The repository-local Release test harness build completed successfully for source fingerprint `511cfb86f3228c4f3dc47c65db992c6191c47be60053b35504245b537f2b4e5c` with zero build errors in 6.70 seconds. It compiles the project-persistence core, undo domain, and selected unit test sources; it does not compile the macOS app model or UI.

Focused `test-without-building` attempts stopped before XCTest discovery because the sandbox denied `com.apple.testmanagerd.control`. The five focused unit suites and the follow-up Domain/undo suite executed zero test cases. The profile contains nine unique selectors; final accounting is passed 0, failed 0, retried 0, missing 9, unexpected 0, unrun 9. The selector list, saved result JSON, catalog registration, and build receipt are retained under `.build-artifacts/test-catalog/` and `.build-artifacts/test-harness/`.

Reader smoke and performance groups were not run after the unit runner failure. CoreSimulator services were unavailable, and the native app build remains blocked by the missing Metal toolchain noted in the native CI section. No app/UI or regression-test pass is claimed. The reusable project-local DerivedData cache is 459 MiB; all three retained local DerivedData trees total about 4.4 GiB. Failed result bundles are retained because the milestone did not pass.
