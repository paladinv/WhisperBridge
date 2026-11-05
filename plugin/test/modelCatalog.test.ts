import assert from "node:assert/strict";
import test from "node:test";
import {
  AVAILABLE_MODELS,
  DEFAULT_MODEL_ID,
  MODEL_CATALOG,
  modelByID,
  modelDownloadBytes,
  modelFileURL,
  supportsLanguage
} from "../src/modelCatalog";
import { DIARIZATION_MODEL } from "../src/diarizationModel";

test("catalog has unique stable identifiers and complete pinned manifests", () => {
  assert.equal(new Set(MODEL_CATALOG.map(model => model.id)).size, MODEL_CATALOG.length);
  assert.ok(modelByID(DEFAULT_MODEL_ID)?.available);
  for (const model of MODEL_CATALOG.filter(candidate => candidate.engine !== "canaryQwen")) {
    assert.match(model.revision, /^[a-f0-9]{40}$/);
    assert.ok(model.files.length > 0);
    assert.ok(model.license.length > 0);
    assert.ok(model.attribution.length > 0);
    assert.ok(modelDownloadBytes(model) > 0);
    for (const file of model.files) {
      assert.ok(file.sizeBytes > 0);
      assert.match(file.sha256, /^[a-f0-9]{64}$/);
      assert.match(modelFileURL(model, file), new RegExp(model.revision));
    }
  }
});

test("only verified native models are selectable", () => {
  const canary = modelByID("canary-qwen-2.5b");
  assert.equal(canary?.available, false);
  assert.ok(canary?.unavailableReason);
  assert.ok(!AVAILABLE_MODELS.some(model => model.id === canary?.id));
  const moss = modelByID("moss-transcribe-diarize-0.9b-mlx-5bit");
  assert.equal(moss?.available, false);
  assert.match(moss?.unavailableReason ?? "", /VQ-adaptor/);
  assert.ok(!AVAILABLE_MODELS.some(model => model.id === moss?.id));
});

test("Nemotron GGUF profile pins both files and its Mac limits", () => {
  const model = modelByID("nemotron-3.5-transcribe-iq4-nl");
  assert.ok(model);
  assert.equal(model.engine, "nemotron");
  assert.equal(model.revision, "dbd06c5cad7a2f33c8e06be2fb3ef814dbd9aa59");
  assert.equal(modelDownloadBytes(model), 21_349_066_752);
  assert.equal(model.minimumMemoryBytes, 32 * 1024 ** 3);
  assert.equal(model.maximumDurationSeconds, 3600);
  assert.equal(model.files.length, 2);
  assert.equal(model.files[0].sha256, "0c47d4ab6c783e7606ec03714b354fab0b2052027a7ea1991e7e2d3009c345ad");
  assert.equal(model.files[1].sha256, "4221029c8a565c4a80c507ffa760c716e595acf663f9f4273ce69910050e7ba2");
  assert.equal(supportsLanguage(model, "auto"), true);
  assert.equal(supportsLanguage(model, "ja"), true);
  assert.equal(supportsLanguage(model, "no"), false);
});

test("diarization assets use repository-root download paths and nested install paths", () => {
  assert.equal(DIARIZATION_MODEL.files.length, 21);
  for (const file of DIARIZATION_MODEL.files) {
    assert.match(file.path, /^speaker-diarization-coreml\//);
    assert.ok(file.sourcePath);
    assert.doesNotMatch(file.sourcePath ?? "", /^speaker-diarization-coreml\//);
    assert.doesNotMatch(modelFileURL(DIARIZATION_MODEL, file), /speaker-diarization-coreml\/speaker-diarization-coreml/);
  }
  assert.equal(
    modelFileURL(DIARIZATION_MODEL, DIARIZATION_MODEL.files[0]),
    "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/1ed7a662fdc7109e36d822db793ee6eebdaf8594/Embedding.mlmodelc/analytics/coremldata.bin"
  );
});

test("offers every official whisper.cpp checkpoint larger than Base", () => {
  const expectedFiles = [
    "ggml-small-q5_1.bin", "ggml-small-q8_0.bin", "ggml-small.bin",
    "ggml-small.en-q5_1.bin", "ggml-small.en-q8_0.bin", "ggml-small.en.bin",
    "ggml-medium-q5_0.bin", "ggml-medium-q8_0.bin", "ggml-medium.bin",
    "ggml-medium.en-q5_0.bin", "ggml-medium.en-q8_0.bin", "ggml-medium.en.bin",
    "ggml-large-v1.bin", "ggml-large-v2-q5_0.bin", "ggml-large-v2-q8_0.bin",
    "ggml-large-v2.bin", "ggml-large-v3-q5_0.bin", "ggml-large-v3.bin",
    "ggml-large-v3-turbo-q5_0.bin", "ggml-large-v3-turbo-q8_0.bin", "ggml-large-v3-turbo.bin"
  ];
  const selectableFiles = AVAILABLE_MODELS
    .filter(model => model.engine === "whisperCpp")
    .flatMap(model => model.files.map(file => file.path));
  for (const expected of expectedFiles) assert.ok(selectableFiles.includes(expected), expected);
});

test("model-specific language compatibility is enforced", () => {
  const moonshine = modelByID("moonshine-tiny-english")!;
  const granite = modelByID("granite-4.0-1b-speech-mlx-5bit")!;
  assert.equal(supportsLanguage(moonshine, "auto"), true);
  assert.equal(supportsLanguage(moonshine, "en"), true);
  assert.equal(supportsLanguage(moonshine, "fr"), false);
  assert.equal(supportsLanguage(granite, "ja"), true);
  assert.equal(supportsLanguage(granite, "zh"), false);
});
