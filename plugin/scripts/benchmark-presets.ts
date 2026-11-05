import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";
import { mkdir, readFile, stat, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { runHelper, type HelperV3Options } from "../src/helper";
import { modelByID } from "../src/modelCatalog";
import { DECODING_PRESETS } from "../src/settings";

const root = path.resolve(__dirname, "../..");
const artifactRoot = path.join(root, ".build-artifacts");
const defaultHelper = path.join(artifactRoot, "DerivedData/Build/Products/Release/WhisperBridgeCLI");
const defaultModelDirectory = path.join(artifactRoot, "research");
const presetNames = ["fast", "balanced", "accurate"] as const;

function usage(): never {
  throw new Error(
    "Usage: npm run benchmark:presets -- <fixture.wav> <reference.txt> [--model whisper-base-multilingual] [--model-directory PATH] [--helper PATH] [--runs 3] [--output PATH]"
  );
}

function parseArguments(args: string[]) {
  const positional: string[] = [];
  const options: Record<string, string> = {};
  for (let index = 0; index < args.length; index += 1) {
    const value = args[index];
    if (!value.startsWith("--")) { positional.push(value); continue; }
    const name = value.slice(2);
    if (!args[index + 1] || args[index + 1].startsWith("--")) throw usage();
    options[name] = args[++index];
  }
  if (positional.length !== 2) throw usage();
  const runs = Number(options.runs ?? "3");
  if (!Number.isInteger(runs) || runs < 1 || runs > 20) throw new Error("--runs must be a whole number from 1 through 20.");
  return {
    audio: path.resolve(root, positional[0]),
    reference: path.resolve(root, positional[1]),
    modelID: options.model ?? "whisper-base-multilingual",
    modelDirectory: path.resolve(root, options["model-directory"] ?? defaultModelDirectory),
    helper: path.resolve(root, options.helper ?? defaultHelper),
    runs,
    output: path.resolve(root, options.output ?? path.join(
      artifactRoot,
      "preset-benchmarks",
      `run-${new Date().toISOString().replace(/[:.]/gu, "-")}.json`
    ))
  };
}

async function sha256(filePath: string): Promise<string> {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(filePath)) hash.update(chunk);
  return hash.digest("hex");
}

function words(value: string): string[] {
  return value.normalize("NFC").toLocaleLowerCase().replace(/[\p{P}\p{S}]/gu, " ").trim().split(/\s+/u).filter(Boolean);
}

function wordErrorRate(reference: string, hypothesis: string): number {
  const expected = words(reference);
  const actual = words(hypothesis);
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
  return expected.length === 0 ? Number(actual.length > 0) : previous[actual.length] / expected.length;
}

function median(values: number[]): number {
  const sorted = [...values].sort((left, right) => left - right);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 === 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle];
}

async function main(): Promise<void> {
  const args = parseArguments(process.argv.slice(2));
  if (!args.audio.startsWith(`${artifactRoot}${path.sep}`) || !args.reference.startsWith(`${artifactRoot}${path.sep}`)) {
    throw new Error("Keep benchmark audio and reference files inside .build-artifacts/.");
  }
  if (!args.modelDirectory.startsWith(`${artifactRoot}${path.sep}`)) throw new Error("Keep benchmark model files inside .build-artifacts/.");
  if (!args.output.startsWith(`${artifactRoot}${path.sep}`)) throw new Error("Keep benchmark output inside .build-artifacts/.");

  const model = modelByID(args.modelID);
  if (!model?.available || model.engine !== "whisperCpp" || !model.entryFile || model.files.length !== 1) {
    throw new Error("The selected model must be an available single-file whisper.cpp checkpoint.");
  }
  const modelPath = path.join(args.modelDirectory, model.entryFile);
  const modelHash = await sha256(modelPath);
  if (modelHash !== model.files[0].sha256) throw new Error("The local model does not match the catalog SHA-256.");
  const audioBytes = await stat(args.audio);
  const audioHash = await sha256(args.audio);
  const referenceHash = await sha256(args.reference);
  const referenceBytes = await readFile(args.reference);
  const reference = referenceBytes.toString("utf8").trim();
  if (!reference) throw new Error("The human reference is empty.");

  const measured: Record<(typeof presetNames)[number], Array<{ run: number; seconds: number; audioSeconds: number; realTimeFactor: number; wordErrorRate: number; peakResidentBytes: number | null }>> = {
    fast: [], balanced: [], accurate: []
  };
  const controller = new AbortController();
  const baseOptions = {
    beamSize: 5, greedyBestOf: 5, patience: 1, temperature: 0, temperatureIncrement: 0.2,
    noSpeechThreshold: 0.6, logProbabilityThreshold: -1
  };

  for (let round = 0; round < args.runs; round += 1) {
    for (let offset = 0; offset < presetNames.length; offset += 1) {
      const name = presetNames[(round + offset) % presetNames.length];
      const start = performance.now();
      let result;
      try {
        result = await runHelper(
          args.audio, model, args.modelDirectory, "en", controller.signal, () => {}, args.helper,
          {
            timestampGranularity: "none",
            diarization: false,
            decodingOptions: {
              ...baseOptions,
              ...DECODING_PRESETS[name]
            } as HelperV3Options["decodingOptions"]
          }
        );
      } catch (error) {
        if (String(error).toLowerCase().includes("protocol version is unsupported")) {
          throw new Error("This helper predates protocol v3. Build the current WhisperBridgeCLI before benchmarking presets.");
        }
        throw error;
      }
      const seconds = (performance.now() - start) / 1_000;
      const audioSeconds = result.duration ?? 0;
      if (!result.text || audioSeconds <= 0) throw new Error(`The ${name} preset returned no transcript or audio duration.`);
      measured[name].push({
        run: round + 1,
        seconds,
        audioSeconds,
        realTimeFactor: audioSeconds / seconds,
        wordErrorRate: wordErrorRate(reference, result.text),
        peakResidentBytes: result.peakResidentBytes ?? null
      });
      process.stdout.write(`${name} run ${round + 1}: ${seconds.toFixed(3)} s, WER ${(measured[name].at(-1)!.wordErrorRate * 100).toFixed(2)}%\n`);
    }
  }

  const summary = Object.fromEntries(presetNames.map(name => [name, {
    medianSeconds: median(measured[name].map(run => run.seconds)),
    medianRealTimeFactor: median(measured[name].map(run => run.realTimeFactor)),
    medianWordErrorRate: median(measured[name].map(run => run.wordErrorRate)),
    medianPeakResidentBytes: (() => {
      const values = measured[name].flatMap(run => run.peakResidentBytes === null ? [] : [run.peakResidentBytes]);
      return values.length ? median(values) : null;
    })(),
    runs: measured[name]
  }]));
  const report = {
    kind: "single-fixture-engineering-benchmark",
    createdAt: new Date().toISOString(),
    modelID: model.id,
    modelSHA256: modelHash,
    audioSHA256: audioHash,
    referenceSHA256: referenceHash,
    audioBytes: audioBytes.size,
    runCountPerPreset: args.runs,
    timingIncludes: "helper launch, model load, audio decode, and transcription; each measured run starts a fresh helper process",
    peakResidentBytesIncludes: "helper process high-water mark from getrusage; null when an older helper does not report it",
    environment: { platform: process.platform, architecture: process.arch, node: process.version, macOSCPU: os.cpus()[0]?.model ?? "unknown", totalMemoryBytes: os.totalmem() },
    results: summary,
    limitation: "A single clean synthetic English fixture compares these decoder settings only. It is not a representative accuracy evaluation or a release claim."
  };
  await mkdir(path.dirname(args.output), { recursive: true });
  await writeFile(args.output, `${JSON.stringify(report, null, 2)}\n`, { encoding: "utf8", mode: 0o600 });
  process.stdout.write(`Saved local engineering results to ${path.relative(root, args.output)}\n`);
}

main().catch(error => {
  process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
  process.exitCode = 1;
});
