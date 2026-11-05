import { spawn } from "node:child_process";
import { access } from "node:fs/promises";
import path from "node:path";
import type { ModelDescriptor, OutputStyle } from "./modelCatalog";
import { sanitizeDiagnosticErrorCode, type DiagnosticErrorCode, type DiagnosticOutcome, type DiagnosticStageCode } from "./diagnostics";

export interface HelperProgress {
  stage: "validating" | "decoding" | "transcribing" | "diarizing";
  fraction?: number;
}

interface HelperEvent {
  type: "stage" | "progress" | "result" | "error" | "diagnostic";
  stage?: HelperProgress["stage"];
  progress?: number;
  text?: string;
  detectedLanguage?: string;
  code?: string;
  message?: string;
  segments?: HelperSegment[];
  speakers?: Array<{ id: string; name: string }>;
  duration?: number;
  durationMs?: number;
  peakResidentBytes?: number;
  transcriptID?: string;
  outcome?: string;
}

export interface HelperDiagnostic {
  stageCode?: DiagnosticStageCode;
  errorCode?: DiagnosticErrorCode;
  outcome?: DiagnosticOutcome;
  durationMs?: number;
}

export interface HelperSegment {
  start?: number;
  end?: number;
  text: string;
  speaker?: string;
  words?: Array<{ start?: number; end?: number; text: string }>;
  overlap?: boolean;
}

export interface HelperResult {
  text: string;
  detectedLanguage?: string;
  segments?: HelperSegment[];
  speakers?: Array<{ id: string; name: string }>;
  duration?: number;
  transcriptID?: string;
  peakResidentBytes?: number;
}

export interface HelperV3Options {
  timeRange?: { start: number; end: number };
  timestampGranularity?: "none" | "segment" | "word";
  diarization?: boolean;
  diarizationModelDirectory?: string;
  decodingOptions?: {
    strategy: "greedy" | "beam";
    beamSize: number;
    greedyBestOf: number;
    patience: number;
    temperature: number;
    temperatureIncrement: number;
    initialPrompt?: string;
    noSpeechThreshold: number;
    logProbabilityThreshold: number;
  };
  library?: { enabled: boolean; dataDirectory?: string; title?: string };
}

export async function resolveHelperPath(environment: NodeJS.ProcessEnv = process.env): Promise<string> {
  const candidates = [
    environment.WHISPERBRIDGE_HELPER_PATH,
    path.resolve(process.cwd(), "native", "macos-arm64", "WhisperBridgeCLI"),
    path.resolve(__dirname, "..", "native", "macos-arm64", "WhisperBridgeCLI"),
    path.resolve(__dirname, "..", "..", "native", "macos-arm64", "WhisperBridgeCLI")
  ].filter((candidate): candidate is string => Boolean(candidate));

  for (const candidate of candidates) {
    try {
      await access(candidate);
      return candidate;
    } catch {
      // Try the next location because LM Studio may compile the plugin into a staging directory.
    }
  }
  throw new Error("The WhisperBridge transcription helper is missing. Reinstall the plugin.");
}

export async function runHelper(
  audioPath: string,
  model: ModelDescriptor,
  modelDirectory: string,
  language: string,
  signal: AbortSignal,
  onProgress: (progress: HelperProgress) => void,
  helperPath?: string,
  options: HelperV3Options = {},
  onDiagnostic?: (event: HelperDiagnostic) => void
): Promise<HelperResult> {
  const executable = helperPath ?? (await resolveHelperPath());
  return await new Promise<HelperResult>((resolve, reject) => {
    const child = spawn(executable, [], { stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    let result: HelperResult | undefined;
    let helperError: Error | undefined;
    let settled = false;
    let forceKillTimer: NodeJS.Timeout | undefined;

    const finish = (error?: Error) => {
      if (settled) return;
      settled = true;
      if (forceKillTimer) clearTimeout(forceKillTimer);
      signal.removeEventListener("abort", abort);
      if (error) reject(error);
      else if (result) resolve(result);
      else reject(helperError ?? new Error("The transcription helper returned no result."));
    };
    const processLine = (line: string) => {
      if (!line.trim()) return;
      let event: HelperEvent;
      try {
        event = JSON.parse(line) as HelperEvent;
      } catch {
        helperError = new Error("The transcription helper returned an invalid response.");
        return;
      }
      if (event.type === "stage" && event.stage) onProgress({ stage: event.stage });
      if (event.type === "progress" && event.stage) {
        onProgress({ stage: event.stage, fraction: event.progress });
      }
      if (event.type === "diagnostic") {
        const stageCode: DiagnosticStageCode | undefined = event.stage === "validating" ? "media_inspection" :
          event.stage === "decoding" ? "audio_decode" : event.stage === "transcribing" ? "transcription" :
            event.stage === "diarizing" ? "diarization" : undefined;
        const outcome = ["started", "succeeded", "failed", "cancelled"].includes(event.outcome ?? "")
          ? event.outcome as DiagnosticOutcome : undefined;
        const durationMs = Number.isFinite(event.durationMs) && event.durationMs! >= 0 ? event.durationMs : undefined;
        if (stageCode !== undefined || outcome !== undefined) {
          onDiagnostic?.({ stageCode, outcome, durationMs, errorCode: event.code === undefined ? undefined : sanitizeDiagnosticErrorCode(event.code) });
        }
      }
      if (event.type === "result" && event.text) {
        result = { text: event.text, detectedLanguage: event.detectedLanguage };
        if (event.segments) result.segments = event.segments;
        if (event.speakers) result.speakers = event.speakers;
        if (event.duration !== undefined) result.duration = event.duration;
        if (event.transcriptID) result.transcriptID = event.transcriptID;
        if (Number.isSafeInteger(event.peakResidentBytes) && event.peakResidentBytes! >= 0) {
          result.peakResidentBytes = event.peakResidentBytes;
        }
      }
      if (event.type === "error") {
        helperError = new Error(event.message || "Transcription failed.");
      }
    };
    const abort = () => {
      helperError = new Error("Transcription was cancelled.");
      child.kill("SIGTERM");
      forceKillTimer = setTimeout(() => child.kill("SIGKILL"), 2_000);
      forceKillTimer.unref();
    };

    signal.addEventListener("abort", abort, { once: true });
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", chunk => {
      stdout += chunk;
      const lines = stdout.split("\n");
      stdout = lines.pop() ?? "";
      for (const line of lines) processLine(line);
    });
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", chunk => {
      const remaining = Math.max(0, 4096 - stderr.length);
      if (remaining > 0) stderr += String(chunk).slice(0, remaining);
    });
    child.on("error", error => finish(error));
    child.on("close", code => {
      processLine(stdout);
      if (code === 0) finish();
      else finish(helperError ?? new Error(stderr.trim() || `The transcription helper exited with code ${code}.`));
    });
    const outputStyle: OutputStyle = model.outputStyle;
    child.stdin.end(JSON.stringify({
      version: 3,
      audioPath,
      modelID: model.id,
      engine: model.engine,
      repository: model.repository,
      modelDirectory,
      entryFile: model.entryFile,
      language,
      outputStyle,
      ...options
    }));
    if (signal.aborted) abort();
  });
}

export async function inspectAudioDuration(audioPath: string, helperPath?: string): Promise<number> {
  const executable = helperPath ?? await resolveHelperPath();
  return await new Promise<number>((resolve, reject) => {
    const child = spawn(executable, [], { stdio: ["pipe", "pipe", "pipe"] });
    let output = "";
    let diagnostics = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", chunk => { output += String(chunk); });
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", chunk => { diagnostics = (diagnostics + String(chunk)).slice(-4096); });
    child.on("error", reject);
    child.on("close", code => {
      for (const line of output.split("\n")) {
        try {
          const event = JSON.parse(line) as { type: string; duration?: number; message?: string };
          if (event.type === "result" && Number.isFinite(event.duration)) { resolve(event.duration!); return; }
          if (event.type === "error") { reject(new Error(event.message ?? "Audio validation failed.")); return; }
        } catch { /* ignore incomplete diagnostics */ }
      }
      reject(new Error(diagnostics.trim() || `Audio validation helper exited with code ${code}.`));
    });
    child.stdin.end(JSON.stringify({ version: 3, action: "inspect_audio", audioPath }));
  });
}
