import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";
import { mkdir, readFile, realpath, stat, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { runHelper, type HelperV3Options } from "../src/helper";
import { modelByID, modelDownloadBytes, supportsLanguage } from "../src/modelCatalog";
import { modelPayloadDirectory } from "../src/modelStore";
import { DECODING_PRESETS } from "../src/settings";

const root = path.resolve(__dirname, "../..");
const artifactRoot = path.join(root, ".build-artifacts");
const presetNames = ["fast", "balanced", "accurate"] as const;
type PresetName = (typeof presetNames)[number] | "model-default";
const corpusTargets: Record<string, { minutes: number; speakers: number }> = {
  en: { minutes: 30, speakers: 10 },
  fr: { minutes: 15, speakers: 5 },
  ja: { minutes: 10, speakers: 3 }
};

interface CorpusItem {
  id: string;
  audio: string;
  reference: string;
  language: string;
  speakerID: string;
}

interface CorpusManifest {
  version: 1;
  name: string;
  source: string;
  license: string;
  referencesAdjudicated: boolean;
  items: CorpusItem[];
}

interface ResolvedCorpusItem extends Omit<CorpusItem, "language"> {
  language: string;
  audio: string;
  reference: string;
  audioBytes: number;
  audioSHA256: string;
  referenceSHA256: string;
}

interface ErrorScore {
  errors: number;
  referenceUnits: number;
  metric: "WER" | "CER";
}

interface Measurement extends ErrorScore {
  itemID: string;
  modelID: string;
  language: string;
  preset: PresetName;
  run: number;
  seconds: number;
  audioSeconds: number;
  realTimeFactor: number;
  peakResidentBytes: number | null;
}

function fail(message: string): never {
  throw new Error(message);
}

function parseArguments(args: string[]) {
  if (args.length === 0) fail("Usage: npm run benchmark:corpus -- <manifest.json> [--model MODEL_ID] [--model-directory PATH] [--helper PATH] [--runs 3] [--output PATH]");
  const manifest = path.resolve(root, args[0]);
  const options = new Map<string, string[]>();
  for (let index = 1; index < args.length; index += 1) {
    const current = args[index];
    if (!current.startsWith("--") || !args[index + 1] || args[index + 1].startsWith("--")) {
      fail("Use option/value pairs after the corpus manifest.");
    }
    const name = current.slice(2);
    options.set(name, [...(options.get(name) ?? []), args[++index]]);
  }
  for (const name of options.keys()) {
    if (!["model", "model-directory", "model-root", "helper", "runs", "output"].includes(name)) fail(`Unknown option --${name}.`);
  }
  const runs = Number(options.get("runs")?.at(-1) ?? "3");
  if (!Number.isInteger(runs) || runs < 1 || runs > 20) fail("--runs must be a whole number from 1 through 20.");
  const modelDirectory = options.get("model-directory")?.at(-1);
  return {
    manifest,
    modelIDs: options.get("model")?.flatMap(value => value.split(",").map(id => id.trim()).filter(Boolean)) ?? ["whisper-base-multilingual"],
    modelDirectory: modelDirectory === undefined ? undefined : path.resolve(root, modelDirectory),
    modelRoots: options.get("model-root") ?? [],
    helper: path.resolve(root, options.get("helper")?.at(-1) ?? ".build-artifacts/DerivedData/Build/Products/Release/WhisperBridgeCLI"),
    runs,
    output: path.resolve(root, options.get("output")?.at(-1) ?? path.join(artifactRoot, "preset-benchmarks", `corpus-${new Date().toISOString().replace(/[:.]/gu, "-")}.json`))
  };
}

async function sha256(filePath: string): Promise<string> {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(filePath)) hash.update(chunk);
  return hash.digest("hex");
}

async function workspaceArtifact(pathValue: string, label: string): Promise<string> {
  const resolved = path.resolve(root, pathValue);
  const actual = await realpath(resolved);
  if (!actual.startsWith(`${artifactRoot}${path.sep}`)) fail(`${label} must resolve inside .build-artifacts/.`);
  return actual;
}

function textUnits(value: string, language: string): string[] {
  const normalized = value.normalize("NFC").toLocaleLowerCase();
  if (language === "ja") return Array.from(normalized.replace(/[\s\p{P}\p{S}]/gu, ""));
  return normalized.replace(/[\p{P}\p{S}]/gu, " ").trim().split(/\s+/u).filter(Boolean);
}

function score(reference: string, hypothesis: string, language: string): ErrorScore {
  const expected = textUnits(reference, language);
  const actual = textUnits(hypothesis, language);
  let previous = Array.from({ length: actual.length + 1 }, (_, index) => index);
  for (let row = 1; row <= expected.length; row += 1) {
    const current = [row];
    for (let column = 1; column <= actual.length; column += 1) {
      current[column] = Math.min(
        previous[column] + 1,
        current[column - 1] + 1,
        previous[column - 1] + (expected[row - 1] === actual[column - 1] ? 0 : 1)
      );
    }
    previous = current;
  }
  return { errors: previous[actual.length], referenceUnits: expected.length, metric: language === "ja" ? "CER" : "WER" };
}

function median(values: number[]): number | null {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 === 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle];
}

function parseManifest(value: unknown): CorpusManifest {
  if (!value || typeof value !== "object" || Array.isArray(value)) fail("The corpus manifest must be a JSON object.");
  const record = value as Record<string, unknown>;
  if (record.version !== 1 || typeof record.name !== "string" || !record.name.trim() ||
      typeof record.source !== "string" || !record.source.trim() || typeof record.license !== "string" || !record.license.trim() ||
      typeof record.referencesAdjudicated !== "boolean" || !Array.isArray(record.items) || record.items.length === 0) {
    fail("The corpus manifest needs version 1, a name, source, license, referencesAdjudicated, and at least one item.");
  }
  const seen = new Set<string>();
  const items = record.items.map((item, index) => {
    if (!item || typeof item !== "object" || Array.isArray(item)) fail(`Corpus item ${index + 1} must be an object.`);
    const row = item as Record<string, unknown>;
    if (![row.id, row.audio, row.reference, row.language, row.speakerID].every(field => typeof field === "string" && field.trim())) {
      fail(`Corpus item ${index + 1} needs id, audio, reference, language, and speakerID strings.`);
    }
    const parsed = row as unknown as CorpusItem;
    if (seen.has(parsed.id)) fail(`Duplicate corpus item ID '${parsed.id}'.`);
    seen.add(parsed.id);
    return parsed;
  });
  return { version: 1, name: record.name, source: record.source, license: record.license, referencesAdjudicated: record.referencesAdjudicated, items };
}

async function main(): Promise<void> {
  const args = parseArguments(process.argv.slice(2));
  const manifestPath = await workspaceArtifact(args.manifest, "The corpus manifest");
  const manifest = parseManifest(JSON.parse(await readFile(manifestPath, "utf8")));
  const outputPath = path.resolve(root, args.output);
  if (!outputPath.startsWith(`${artifactRoot}${path.sep}`)) fail("Keep benchmark output inside .build-artifacts/.");
  const helper = await workspaceArtifact(args.helper, "The helper executable");
  const models = args.modelIDs.map(id => {
    const model = modelByID(id);
    if (!model?.available) {
      fail(`Model '${id}' must be available in the supported model catalog.`);
    }
    return model;
  });
  if (new Set(models.map(model => model.id)).size !== models.length) fail("A model was selected more than once.");

  const configuredRoots = new Map<string, string>();
  for (const mapping of args.modelRoots) {
    const separator = mapping.indexOf("=");
    if (separator <= 0 || separator === mapping.length - 1) fail("Use --model-root MODEL_ID=PATH.");
    const id = mapping.slice(0, separator);
    if (configuredRoots.has(id)) fail(`Model root for '${id}' was provided more than once.`);
    configuredRoots.set(id, await workspaceArtifact(mapping.slice(separator + 1), `The ${id} model root`));
  }
  for (const id of configuredRoots.keys()) {
    if (!models.some(model => model.id === id)) fail(`Model root was provided for unselected model '${id}'.`);
  }

  const localModels: Array<{ model: (typeof models)[number]; root: string; payload: string; hashes: string[] }> = [];
  for (const model of models) {
    const defaultRoot = models.length === 1
      ? args.modelDirectory ?? path.join(artifactRoot, "research")
      : path.join(args.modelDirectory ?? path.join(artifactRoot, "benchmark-models"), model.id, model.revision);
    const modelRoot = await workspaceArtifact(configuredRoots.get(model.id) ?? defaultRoot, `The ${model.id} model root`);
    const payload = await workspaceArtifact(modelPayloadDirectory(model, modelRoot), `The ${model.id} model payload`);
    const hashes: string[] = [];
    for (const file of model.files) {
      const modelFile = await workspaceArtifact(path.join(payload, file.path), `The ${model.id} model file '${file.path}'`);
      const actualHash = await sha256(modelFile);
      if (actualHash !== file.sha256) fail(`The ${model.id} file '${file.path}' does not match the pinned catalog SHA-256.`);
      hashes.push(actualHash);
    }
    localModels.push({ model, root: modelRoot, payload, hashes });
  }

  const fixtures: ResolvedCorpusItem[] = [];
  for (const item of manifest.items) {
    const audio = await workspaceArtifact(item.audio, `Audio for '${item.id}'`);
    const referencePath = await workspaceArtifact(item.reference, `Reference for '${item.id}'`);
    const language = item.language.toLowerCase();
    if (!localModels.some(({ model }) => supportsLanguage(model, language))) fail(`No selected model supports '${language}' from item '${item.id}'.`);
    const referenceBytes = await readFile(referencePath);
    const reference = referenceBytes.toString("utf8").trim();
    if (!reference) fail(`The reference for '${item.id}' is empty.`);
    fixtures.push({
      ...item,
      language,
      audio,
      reference,
      audioBytes: (await stat(audio)).size,
      audioSHA256: await sha256(audio),
      referenceSHA256: await sha256(referencePath)
    });
  }

  const measurements: Measurement[] = [];
  const baseOptions = {
    beamSize: 5, greedyBestOf: 5, patience: 1, temperature: 0, temperatureIncrement: 0.2,
    noSpeechThreshold: 0.6, logProbabilityThreshold: -1
  };
  process.stdout.write(`Benchmarking ${fixtures.length} fixture(s), ${models.length} model(s), ${args.runs} run(s) per preset.\n`);
  for (let run = 0; run < args.runs; run += 1) {
    for (const local of localModels) {
      for (const fixture of fixtures) {
        if (!supportsLanguage(local.model, fixture.language)) continue;
        const modelPresets: readonly PresetName[] = local.model.engine === "whisperCpp" ? presetNames : ["model-default"];
        for (let offset = 0; offset < modelPresets.length; offset += 1) {
          const preset = modelPresets[(run + offset) % modelPresets.length];
          const started = performance.now();
          let result: Awaited<ReturnType<typeof runHelper>>;
          try {
            result = await runHelper(
              fixture.audio, local.model, local.root, fixture.language, new AbortController().signal, () => {}, helper,
              {
                timestampGranularity: "none",
                diarization: false,
                decodingOptions: preset === "model-default" ? undefined : { ...baseOptions, ...DECODING_PRESETS[preset] } as HelperV3Options["decodingOptions"]
              }
            );
          } catch (error) {
            if (String(error).toLowerCase().includes("protocol version is unsupported")) {
              throw new Error("The packaged helper predates protocol v3. Build the current WhisperBridgeCLI before running the corpus benchmark.");
            }
            throw error;
          }
          const seconds = (performance.now() - started) / 1_000;
          const audioSeconds = result.duration ?? 0;
          if (!result.text || audioSeconds <= 0) fail(`Run ${run + 1} for '${fixture.id}' with '${preset}' returned no text or duration.`);
          const itemScore = score(fixture.reference, result.text, fixture.language);
          measurements.push({
            itemID: fixture.id, modelID: local.model.id, language: fixture.language, preset,
            run: run + 1, seconds, audioSeconds, realTimeFactor: audioSeconds / seconds,
            ...itemScore, peakResidentBytes: result.peakResidentBytes ?? null
          });
          process.stdout.write(`${local.model.id} ${fixture.language} ${preset} run ${run + 1}: ${seconds.toFixed(2)} s, ${itemScore.metric} ${(100 * itemScore.errors / Math.max(itemScore.referenceUnits, 1)).toFixed(2)}%\n`);
        }
      }
    }
  }

  const grouped = new Map<string, Measurement[]>();
  for (const measurement of measurements) {
    const key = `${measurement.modelID}\0${measurement.language}\0${measurement.preset}`;
    grouped.set(key, [...(grouped.get(key) ?? []), measurement]);
  }
  const summaries = [...grouped.entries()].map(([key, values]) => {
    const [modelID, language, preset] = key.split("\0");
    const totalErrors = values.reduce((sum, value) => sum + value.errors, 0);
    const totalReferenceUnits = values.reduce((sum, value) => sum + value.referenceUnits, 0);
    return {
      modelID, language, preset, metric: language === "ja" ? "CER" : "WER",
      corpusErrorRate: totalReferenceUnits ? totalErrors / totalReferenceUnits : null,
      totalErrors, totalReferenceUnits,
      fixtureCount: new Set(values.map(value => value.itemID)).size,
      medianSeconds: median(values.map(value => value.seconds)),
      medianRealTimeFactor: median(values.map(value => value.realTimeFactor)),
      medianPeakResidentBytes: median(values.flatMap(value => value.peakResidentBytes === null ? [] : [value.peakResidentBytes]))
    };
  });

  const coverage = Object.fromEntries([...new Set(fixtures.map(fixture => fixture.language))].map(language => {
    const languageFixtures = fixtures.filter(fixture => fixture.language === language);
    return [language, {
      durationMinutes: languageFixtures.reduce((sum, fixture) => sum + (measurements.find(value => value.itemID === fixture.id)?.audioSeconds ?? 0), 0) / 60,
      speakerCount: new Set(languageFixtures.map(fixture => fixture.speakerID)).size
    }];
  }));
  const releaseCoverageMet = manifest.referencesAdjudicated && Object.entries(corpusTargets).every(([language, target]) => {
    const actual = coverage[language as keyof typeof coverage] as { durationMinutes: number; speakerCount: number } | undefined;
    return actual !== undefined && actual.durationMinutes >= target.minutes && actual.speakerCount >= target.speakers;
  });
  const report = {
    kind: "licensed-corpus-decoding-benchmark",
    createdAt: new Date().toISOString(),
    corpus: { name: manifest.name, source: manifest.source, license: manifest.license, referencesAdjudicated: manifest.referencesAdjudicated, manifestSHA256: await sha256(manifestPath) },
    helper: { path: path.relative(root, helper), sha256: await sha256(helper) },
    models: localModels.map(({ model, hashes }) => ({ id: model.id, engine: model.engine, fileSHA256s: hashes, downloadBytes: modelDownloadBytes(model), catalogEstimatedPeakMemoryBytes: model.estimatedPeakMemoryBytes })),
    fixtures: fixtures.map(({ id, language, speakerID, audioBytes, audioSHA256, referenceSHA256 }) => ({ id, language, speakerID, audioBytes, audioSHA256, referenceSHA256 })),
    runCountPerPreset: args.runs,
    timingIncludes: "fresh helper launch, model load, audio decode, and transcription for each measured run",
    peakResidentBytesIncludes: "helper process high-water mark from getrusage; null when a helper does not report it",
    environment: { platform: process.platform, architecture: process.arch, node: process.version, macOSCPU: os.cpus()[0]?.model ?? "unknown", totalMemoryBytes: os.totalmem() },
    coverage,
    releaseCorpusTargets: corpusTargets,
    releaseCorpusCoverageMet: releaseCoverageMet,
    summaries,
    measurements,
    limitation: "Results describe only the supplied licensed corpus and this host. Treat them as release-quality evidence only when references are independently adjudicated and the release corpus targets are met."
  };
  await mkdir(path.dirname(outputPath), { recursive: true });
  await writeFile(outputPath, `${JSON.stringify(report, null, 2)}\n`, { encoding: "utf8", mode: 0o600 });
  process.stdout.write(`Saved corpus results to ${path.relative(root, outputPath)}. Release corpus coverage ${releaseCoverageMet ? "met" : "not met"}.\n`);
}

main().catch(error => {
  process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
  process.exitCode = 1;
});
