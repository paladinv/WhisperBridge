import { randomUUID } from "node:crypto";
import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { dataDirectory } from "./modelStore";

function consentPath(environment: NodeJS.ProcessEnv = process.env): string {
  return path.join(dataDirectory(environment), "diarization-consent-v1.json");
}

export async function hasDiarizationConsent(environment: NodeJS.ProcessEnv = process.env): Promise<boolean> {
  try {
    const value = JSON.parse(await readFile(consentPath(environment), "utf8")) as Record<string, unknown>;
    return value.version === 1 && value.accepted === true;
  } catch {
    return false;
  }
}

export async function recordDiarizationConsent(environment: NodeJS.ProcessEnv = process.env): Promise<void> {
  const destination = consentPath(environment);
  await mkdir(path.dirname(destination), { recursive: true, mode: 0o700 });
  const temporary = `${destination}.partial-${randomUUID()}`;
  try {
    await writeFile(temporary, `${JSON.stringify({ version: 1, accepted: true })}\n`, { encoding: "utf8", mode: 0o600 });
    await rename(temporary, destination);
  } catch (error) {
    await rm(temporary, { force: true });
    throw error;
  }
}
