import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdir, readFile, readdir, stat } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import {
  createDiagnosticEvent,
  DIAGNOSTIC_RETENTION_MS,
  isDiagnosticEvent,
  LocalDiagnosticRecorder,
  sanitizeDiagnosticErrorCode
} from "../src/diagnostics";

const artifactRoot = path.resolve(__dirname, "..", ".test-artifacts", "diagnostics");

function locations(name: string): { logs: string; exports: string } {
  const root = path.join(artifactRoot, `${name}-${randomUUID()}`);
  return { logs: path.join(root, "logs"), exports: path.join(root, "exports") };
}

test("diagnostic schema rejects private and arbitrary fields", () => {
  const operationID = randomUUID();
  const safe = createDiagnosticEvent({
    component: "plugin", eventCode: "operation_started", operationID,
    modelID: "whisper_base", engineID: "whisper_cpp"
  });
  assert.ok(safe && isDiagnosticEvent(safe));
  assert.equal(createDiagnosticEvent({
    component: "plugin", eventCode: "operation_started", operationID,
    modelID: "/Users/private/meeting.wav" as never
  }), null);
  assert.equal(isDiagnosticEvent({ ...safe, transcript: "PRIVATE_MARKER" }), false);
  assert.equal(isDiagnosticEvent({ ...safe, message: "raw helper stderr" }), false);
  assert.equal(sanitizeDiagnosticErrorCode("/Users/private/error"), "unknown");
});

test("recorder is asynchronous, concurrent-safe, bounded, and uses private permissions", async () => {
  const { logs, exports } = locations("bounded");
  const recorder = new LocalDiagnosticRecorder(logs, exports, () => new Date(), 1_000, 3);
  for (let index = 0; index < 60; index += 1) {
    recorder.record({
      component: index % 2 ? "helper" : "plugin",
      eventCode: index % 2 ? "stage_changed" : "operation_started",
      operationID: randomUUID(),
      stageCode: index % 2 ? "transcription" : undefined
    });
  }
  await recorder.flush();
  const files = (await readdir(logs)).filter(file => file.endsWith(".jsonl"));
  assert.ok(files.length > 1);
  assert.ok(files.length <= 3);
  let total = 0;
  for (const file of files) {
    const metadata = await stat(path.join(logs, file));
    total += metadata.size;
    assert.ok(metadata.size <= 1_000);
    assert.equal(metadata.mode & 0o777, 0o600);
  }
  assert.ok(total <= 3_000);
  assert.equal((await stat(logs)).mode & 0o777, 0o700);
});

test("export expires old data and excludes malformed or privacy-unsafe records", async () => {
  const { logs, exports } = locations("export");
  const now = new Date("2026-09-15T12:00:00.000Z");
  await mkdir(logs, { recursive: true, mode: 0o700 });
  const valid = createDiagnosticEvent({
    component: "plugin", eventCode: "operation_completed", operationID: randomUUID(), outcome: "succeeded", durationMs: 149
  }, now)!;
  const expired = createDiagnosticEvent({
    component: "plugin", eventCode: "operation_failed", operationID: randomUUID(), outcome: "failed", errorCode: "unknown"
  }, new Date(now.getTime() - DIAGNOSTIC_RETENTION_MS - 1))!;
  const unsafe = { ...valid, prompt: "PRIVATE_MARKER /Users/alice/recording.wav" };
  await import("node:fs/promises").then(fs => fs.writeFile(
    path.join(logs, "events-0.jsonl"),
    `${JSON.stringify(expired)}\nnot-json\n${JSON.stringify(unsafe)}\n${JSON.stringify(valid)}\n`,
    { mode: 0o600 }
  ));
  const recorder = new LocalDiagnosticRecorder(logs, exports, () => now);
  const destination = await recorder.export();
  const raw = await readFile(destination, "utf8");
  const document = JSON.parse(raw) as { source: string; schema_version: number; exported_at: string; events: unknown[] };
  assert.equal(document.source, "plugin");
  assert.equal(document.schema_version, 1);
  assert.equal(document.exported_at, now.toISOString());
  assert.match(destination, /whisperbridge-diagnostics-2026-09-15T12-00-00\.000Z\.json$/);
  assert.deepEqual(document.events, [valid]);
  assert.doesNotMatch(raw, /PRIVATE_MARKER|Users\/alice|recording\.wav|not-json/);
  assert.equal((await stat(destination)).mode & 0o777, 0o600);
  assert.equal((await stat(exports)).mode & 0o777, 0o700);
});
