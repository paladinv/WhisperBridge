import assert from "node:assert/strict";
import test from "node:test";
import { mkdir, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import { hasDiarizationConsent, recordDiarizationConsent } from "../src/diarizationConsent";

test("speaker-model consent is absent by default and persists atomically with private permissions", async () => {
  const root = path.resolve("..", ".build-artifacts", "diarization-consent-test");
  const environment = { WHISPERBRIDGE_DATA_DIR: root } as NodeJS.ProcessEnv;
  await rm(root, { recursive: true, force: true });
  assert.equal(await hasDiarizationConsent(environment), false);

  await recordDiarizationConsent(environment);
  assert.equal(await hasDiarizationConsent(environment), true);
  const destination = path.join(root, "diarization-consent-v1.json");
  assert.equal((await stat(destination)).mode & 0o777, 0o600);
  assert.deepEqual((await stat(root)).isDirectory(), true);
});

test("corrupt speaker-model consent never grants download authority", async () => {
  const root = path.resolve("..", ".build-artifacts", "diarization-consent-corrupt-test");
  const environment = { WHISPERBRIDGE_DATA_DIR: root } as NodeJS.ProcessEnv;
  await rm(root, { recursive: true, force: true });
  await mkdir(root, { recursive: true });
  await writeFile(path.join(root, "diarization-consent-v1.json"), "{broken", "utf8");
  assert.equal(await hasDiarizationConsent(environment), false);
});
