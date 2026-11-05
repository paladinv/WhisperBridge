import { randomUUID } from "node:crypto";
import { chmod, mkdir, open, readFile, readdir, rename, stat, unlink, writeFile } from "node:fs/promises";
import path from "node:path";
import { dataDirectory } from "./modelStore";

export const DIAGNOSTIC_SCHEMA_VERSION = 1 as const;
export const DIAGNOSTIC_RETENTION_MS = 7 * 24 * 60 * 60 * 1_000;
export const DIAGNOSTIC_FILE_LIMIT_BYTES = 1_048_576;
export const DIAGNOSTIC_TOTAL_LIMIT_BYTES = 5 * DIAGNOSTIC_FILE_LIMIT_BYTES;

export const diagnosticSeverities = ["debug", "info", "warning", "error"] as const;
export const diagnosticComponents = ["plugin", "helper"] as const;
export const diagnosticEventCodes = [
  "operation_started", "stage_changed", "operation_completed", "operation_cancelled", "operation_failed"
] as const;
export const diagnosticStageCodes = ["media_inspection", "audio_decode", "transcription", "diarization"] as const;
export const diagnosticErrorCodes = [
  "cancelled", "invalid_input", "unsupported_format", "permission_denied", "unavailable", "model_missing",
  "model_invalid", "download_failed", "decode_failed", "inference_failed", "export_failed", "storage_failed", "unknown"
] as const;
export const diagnosticOutcomes = ["succeeded", "failed", "cancelled"] as const;
export const diagnosticModelIdentifiers = [
  "whisper_tiny", "whisper_base", "whisper_small", "whisper_medium", "whisper_large", "whisper_large_turbo",
  "parakeet", "moss", "cohere", "granite", "nemotron", "unknown"
] as const;
export const diagnosticEngineIdentifiers = ["whisper_cpp", "mlx", "nemotron_cpp", "fluid_audio", "system", "unknown"] as const;

export type DiagnosticSeverity = typeof diagnosticSeverities[number];
export type DiagnosticComponent = typeof diagnosticComponents[number];
export type DiagnosticEventCode = typeof diagnosticEventCodes[number];
export type DiagnosticStageCode = typeof diagnosticStageCodes[number];
export type DiagnosticErrorCode = typeof diagnosticErrorCodes[number];
export type DiagnosticOutcome = typeof diagnosticOutcomes[number];
export type DiagnosticModelIdentifier = typeof diagnosticModelIdentifiers[number];
export type DiagnosticEngineIdentifier = typeof diagnosticEngineIdentifiers[number];

export interface DiagnosticEvent {
  schema_version: typeof DIAGNOSTIC_SCHEMA_VERSION;
  timestamp: string;
  severity: DiagnosticSeverity;
  component: DiagnosticComponent;
  event: DiagnosticEventCode;
  operation_id: string;
  stage?: DiagnosticStageCode;
  error?: DiagnosticErrorCode;
  model?: DiagnosticModelIdentifier;
  engine?: DiagnosticEngineIdentifier;
  outcome?: DiagnosticOutcome;
  duration_ms?: number;
  versions: { app_version: "lm-studio"; plugin_version: "0.1.0"; protocol_version: "3" };
}

export interface DiagnosticInput {
  severity?: DiagnosticSeverity;
  component: DiagnosticComponent;
  eventCode: DiagnosticEventCode;
  operationID: string;
  stageCode?: DiagnosticStageCode;
  errorCode?: DiagnosticErrorCode;
  modelID?: DiagnosticModelIdentifier;
  engineID?: DiagnosticEngineIdentifier;
  outcome?: DiagnosticOutcome;
  durationMs?: number;
}

export interface DiagnosticRecorder {
  record(input: DiagnosticInput): void;
  export(): Promise<string>;
  flush(): Promise<void>;
}

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function includes<T extends string>(values: readonly T[], value: unknown): value is T {
  return typeof value === "string" && values.includes(value as T);
}

export function sanitizeDiagnosticErrorCode(code: unknown): DiagnosticErrorCode {
  switch (code) {
    case "cancelled": return "cancelled";
    case "invalid_audio": case "invalid_language": case "malformed_request": return "invalid_input";
    case "model_unavailable": return "model_missing";
    case "unsupported_macos": case "unsupported_protocol": return "unavailable";
    default: return includes(diagnosticErrorCodes, code) ? code : "unknown";
  }
}

export function diagnosticModelIdentifier(modelID: string): DiagnosticModelIdentifier {
  if (modelID.includes("tiny")) return "whisper_tiny";
  if (modelID.includes("base")) return "whisper_base";
  if (modelID.includes("small")) return "whisper_small";
  if (modelID.includes("medium")) return "whisper_medium";
  if (modelID.includes("large-v3-turbo")) return "whisper_large_turbo";
  if (modelID.includes("large")) return "whisper_large";
  if (modelID.includes("parakeet")) return "parakeet";
  if (modelID.includes("moss")) return "moss";
  if (modelID.includes("cohere")) return "cohere";
  if (modelID.includes("granite")) return "granite";
  if (modelID.includes("nemotron")) return "nemotron";
  return "unknown";
}

export function diagnosticEngineIdentifier(engineID: string): DiagnosticEngineIdentifier {
  if (engineID === "whisperCpp") return "whisper_cpp";
  if (["parakeet", "moss", "cohere", "granite"].includes(engineID)) return "mlx";
  if (engineID === "nemotron") return "nemotron_cpp";
  return "unknown";
}

export function createDiagnosticEvent(input: DiagnosticInput, now = new Date()): DiagnosticEvent | null {
  if (!includes(diagnosticComponents, input.component) || !includes(diagnosticEventCodes, input.eventCode)) return null;
  if (!uuidPattern.test(input.operationID)) return null;
  if (input.stageCode !== undefined && !includes(diagnosticStageCodes, input.stageCode)) return null;
  if (input.errorCode !== undefined && !includes(diagnosticErrorCodes, input.errorCode)) return null;
  if (input.outcome !== undefined && !includes(diagnosticOutcomes, input.outcome)) return null;
  if (input.modelID !== undefined && !includes(diagnosticModelIdentifiers, input.modelID)) return null;
  if (input.engineID !== undefined && !includes(diagnosticEngineIdentifiers, input.engineID)) return null;
  if (input.severity !== undefined && !includes(diagnosticSeverities, input.severity)) return null;
  if (input.errorCode !== undefined && input.eventCode !== "operation_failed") return null;
  if (input.outcome === "failed" && input.eventCode !== "operation_failed") return null;
  if (input.outcome === "cancelled" && input.eventCode !== "operation_cancelled") return null;
  const timestamp = now.toISOString();
  if (!Number.isFinite(now.getTime())) return null;
  const event: DiagnosticEvent = {
    schema_version: DIAGNOSTIC_SCHEMA_VERSION,
    timestamp,
    severity: input.severity ?? "info",
    component: input.component,
    event: input.eventCode,
    operation_id: input.operationID,
    versions: { app_version: "lm-studio", plugin_version: "0.1.0", protocol_version: "3" }
  };
  if (input.stageCode !== undefined) event.stage = input.stageCode;
  if (input.errorCode !== undefined) event.error = input.errorCode;
  if (input.modelID !== undefined) event.model = input.modelID;
  if (input.engineID !== undefined) event.engine = input.engineID;
  if (input.outcome !== undefined) event.outcome = input.outcome;
  if (input.durationMs !== undefined && Number.isFinite(input.durationMs) && input.durationMs >= 0) {
    event.duration_ms = Math.min(DIAGNOSTIC_RETENTION_MS, Math.round(input.durationMs / 100) * 100);
  }
  return event;
}

export function isDiagnosticEvent(value: unknown): value is DiagnosticEvent {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const item = value as Record<string, unknown>;
  const allowed = new Set([
    "schema_version", "timestamp", "severity", "component", "event", "operation_id", "stage",
    "error", "model", "engine", "outcome", "duration_ms", "versions"
  ]);
  if (Object.keys(item).some(key => !allowed.has(key))) return false;
  if (item.schema_version !== 1) return false;
  if (!includes(diagnosticSeverities, item.severity) || !includes(diagnosticComponents, item.component) ||
      !includes(diagnosticEventCodes, item.event) || typeof item.timestamp !== "string" ||
      !Number.isFinite(Date.parse(item.timestamp)) || typeof item.operation_id !== "string" ||
      !uuidPattern.test(item.operation_id)) return false;
  if (item.stage !== undefined && !includes(diagnosticStageCodes, item.stage)) return false;
  if (item.error !== undefined && !includes(diagnosticErrorCodes, item.error)) return false;
  if (item.outcome !== undefined && !includes(diagnosticOutcomes, item.outcome)) return false;
  if (item.error !== undefined && item.event !== "operation_failed") return false;
  if (item.outcome === "failed" && item.event !== "operation_failed") return false;
  if (item.outcome === "cancelled" && item.event !== "operation_cancelled") return false;
  if (item.model !== undefined && !includes(diagnosticModelIdentifiers, item.model)) return false;
  if (item.engine !== undefined && !includes(diagnosticEngineIdentifiers, item.engine)) return false;
  if (item.duration_ms !== undefined &&
      (typeof item.duration_ms !== "number" || !Number.isFinite(item.duration_ms) || item.duration_ms < 0 || item.duration_ms > DIAGNOSTIC_RETENTION_MS)) return false;
  const versions = item.versions as Record<string, unknown> | undefined;
  if (!versions || Object.keys(versions).sort().join(",") !== "app_version,plugin_version,protocol_version" ||
      versions.app_version !== "lm-studio" || versions.plugin_version !== "0.1.0" || versions.protocol_version !== "3") return false;
  return true;
}

export class LocalDiagnosticRecorder implements DiagnosticRecorder {
  private queue: Promise<void> = Promise.resolve();
  private lastPrune = 0;

  constructor(
    private readonly root = path.join(dataDirectory(), "diagnostics"),
    private readonly exportRoot = path.join(dataDirectory(), "diagnostic-exports"),
    private readonly now: () => Date = () => new Date(),
    private readonly fileLimitBytes = DIAGNOSTIC_FILE_LIMIT_BYTES,
    private readonly fileCount = DIAGNOSTIC_TOTAL_LIMIT_BYTES / DIAGNOSTIC_FILE_LIMIT_BYTES
  ) {}

  record(input: DiagnosticInput): void {
    const event = createDiagnosticEvent(input, this.now());
    if (!event) return;
    this.queue = this.queue.then(() => this.append(event)).catch(() => {});
  }

  async flush(): Promise<void> {
    await this.queue;
  }

  async export(): Promise<string> {
    await this.flush();
    const events = await this.readValidEvents();
    await mkdir(this.exportRoot, { recursive: true, mode: 0o700 });
    await chmod(this.exportRoot, 0o700);
    const exportedAt = this.now().toISOString();
    const filenameTimestamp = exportedAt.replaceAll(":", "-");
    const destination = path.join(this.exportRoot, `whisperbridge-diagnostics-${filenameTimestamp}.json`);
    const temporary = `${destination}.${randomUUID()}.partial`;
    const document = {
      schema_version: DIAGNOSTIC_SCHEMA_VERSION,
      exported_at: exportedAt,
      source: "plugin",
      events
    };
    try {
      await writeFile(temporary, JSON.stringify(document, null, 2), { encoding: "utf8", mode: 0o600, flag: "wx" });
      await chmod(temporary, 0o600);
      await rename(temporary, destination);
      return destination;
    } catch (error) {
      try { await unlink(temporary); } catch { /* no partial file existed */ }
      throw error;
    }
  }

  private async append(event: DiagnosticEvent): Promise<void> {
    await mkdir(this.root, { recursive: true, mode: 0o700 });
    await chmod(this.root, 0o700);
    if (this.now().getTime() - this.lastPrune >= 60 * 60 * 1_000) await this.prune();
    const line = `${JSON.stringify(event)}\n`;
    let currentSize = 0;
    try { currentSize = (await stat(path.join(this.root, "events-0.jsonl"))).size; } catch { /* first event */ }
    if (currentSize + Buffer.byteLength(line) > this.fileLimitBytes) await this.rotate();
    const handle = await open(path.join(this.root, "events-0.jsonl"), "a", 0o600);
    try { await handle.writeFile(line, "utf8"); } finally { await handle.close(); }
    await chmod(path.join(this.root, "events-0.jsonl"), 0o600);
  }

  private async rotate(): Promise<void> {
    try { await unlink(path.join(this.root, `events-${this.fileCount - 1}.jsonl`)); } catch { /* oldest file absent */ }
    for (let index = this.fileCount - 2; index >= 0; index -= 1) {
      try { await rename(path.join(this.root, `events-${index}.jsonl`), path.join(this.root, `events-${index + 1}.jsonl`)); } catch { /* source absent */ }
    }
  }

  private async prune(): Promise<void> {
    this.lastPrune = this.now().getTime();
    const cutoff = this.lastPrune - DIAGNOSTIC_RETENTION_MS;
    for (const file of await this.logFiles()) {
      let retained = "";
      try {
        const lines = (await readFile(path.join(this.root, file), "utf8")).split("\n");
        retained = lines.flatMap(line => {
          if (!line) return [];
          try {
            const event = JSON.parse(line) as unknown;
            return isDiagnosticEvent(event) && Date.parse(event.timestamp) >= cutoff ? [JSON.stringify(event)] : [];
          } catch { return []; }
        }).join("\n");
        if (retained) retained += "\n";
        await writeFile(path.join(this.root, file), retained, { encoding: "utf8", mode: 0o600 });
      } catch { /* malformed or inaccessible logs are ignored */ }
    }
  }

  private async readValidEvents(): Promise<DiagnosticEvent[]> {
    const cutoff = this.now().getTime() - DIAGNOSTIC_RETENTION_MS;
    const events: DiagnosticEvent[] = [];
    for (const file of await this.logFiles()) {
      try {
        for (const line of (await readFile(path.join(this.root, file), "utf8")).split("\n")) {
          if (!line) continue;
          try {
            const event = JSON.parse(line) as unknown;
            if (isDiagnosticEvent(event) && Date.parse(event.timestamp) >= cutoff) events.push(event);
          } catch { /* malformed records do not hide later valid records */ }
        }
      } catch { /* invalid files and records are excluded from exports */ }
    }
    return events.sort((left, right) => left.timestamp.localeCompare(right.timestamp));
  }

  private async logFiles(): Promise<string[]> {
    try {
      return (await readdir(this.root)).filter(file => {
        const match = /^events-(\d+)\.jsonl$/.exec(file);
        return match !== null && Number(match[1]) < this.fileCount;
      }).sort().reverse();
    } catch { return []; }
  }
}

let sharedRecorder: LocalDiagnosticRecorder | undefined;

export function diagnostics(): LocalDiagnosticRecorder {
  sharedRecorder ??= new LocalDiagnosticRecorder();
  return sharedRecorder;
}
