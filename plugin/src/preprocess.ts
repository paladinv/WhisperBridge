import type { ChatMessage, PromptPreprocessorController } from "@lmstudio/sdk";
import { randomUUID } from "node:crypto";
import { performance } from "node:perf_hooks";
import { configSchematics } from "./config";
import { TRANSCRIPT_MARKER } from "./constants";
import { inspectAudioDuration, runHelper, type HelperProgress } from "./helper";
import { ensureModel } from "./modelStore";
import { dataDirectory, isModelInstalled, modelDirectory as storedModelDirectory } from "./modelStore";
import { DIARIZATION_MODEL } from "./diarizationModel";
import { hasDiarizationConsent, recordDiarizationConsent } from "./diarizationConsent";
import { modelByID, supportsLanguage } from "./modelCatalog";
import {
  diagnosticEngineIdentifier, diagnosticModelIdentifier, diagnostics,
  type DiagnosticInput, type DiagnosticRecorder
} from "./diagnostics";
import { formatPrompt, formatStructuredTranscript, isSupportedAudio, validateAudio } from "./prompt";
import {
  latestHistorySettings,
  loadGlobalSettings,
  parseDirective,
  resolveSettings,
  saveGlobalSettings
} from "./settings";

export interface PreprocessDependencies {
  ensureModel: typeof ensureModel;
  ensureDiarizationModel: typeof ensureModel;
  isDiarizationModelInstalled: typeof isModelInstalled;
  hasDiarizationConsent: typeof hasDiarizationConsent;
  recordDiarizationConsent: typeof recordDiarizationConsent;
  runHelper: typeof runHelper;
  validateContext: typeof validateContext;
  loadGlobalSettings: typeof loadGlobalSettings;
  saveGlobalSettings: typeof saveGlobalSettings;
  inspectAudioDuration?: typeof inspectAudioDuration;
  diagnostics?: DiagnosticRecorder;
}

async function validateContext(
  ctl: PromptPreprocessorController,
  prompt: string,
  existingHistory?: Awaited<ReturnType<PromptPreprocessorController["pullHistory"]>>
): Promise<void> {
  const model = await ctl.client.llm.model();
  const history = existingHistory ?? await ctl.pullHistory();
  history.append("user", prompt);
  const formatted = await model.applyPromptTemplate(history);
  const tokenCount = await model.countTokens(formatted);
  const contextLength = await model.getContextLength();
  if (tokenCount > contextLength) {
    throw new Error(
      `The transcript does not fit this model's ${contextLength.toLocaleString()}-token context. ` +
      "Use a model with a larger context or transcribe a shorter recording."
    );
  }
}

const defaultDependencies: PreprocessDependencies = {
  ensureModel,
  ensureDiarizationModel: ensureModel,
  isDiarizationModelInstalled: isModelInstalled,
  hasDiarizationConsent,
  recordDiarizationConsent,
  runHelper,
  validateContext,
  loadGlobalSettings,
  saveGlobalSettings,
  inspectAudioDuration
};

function recordDiagnostic(recorder: DiagnosticRecorder, input: DiagnosticInput): void {
  try { recorder.record(input); } catch { /* diagnostics must never affect an audio job */ }
}

function statusText(progress: HelperProgress): string {
  const percent = progress.fraction === undefined ? "" : ` (${Math.round(progress.fraction * 100)}%)`;
  switch (progress.stage) {
    case "validating": return "Checking audio…";
    case "decoding": return `Preparing audio…${percent}`;
    case "transcribing": return `Transcribing locally…${percent}`;
    case "diarizing": return `Detecting speakers…${percent}`;
  }
}

export function createPreprocessor(dependencies: PreprocessDependencies = defaultDependencies) {
  return async function preprocess(
    ctl: PromptPreprocessorController,
    userMessage: ChatMessage
  ): Promise<ChatMessage> {
    const originalText = userMessage.getText();
    if (originalText.includes(TRANSCRIPT_MARKER)) return userMessage;

    if (originalText === "/wb diagnostics export") {
      const status = ctl.createStatus({ status: "loading", text: "Exporting local diagnostics…" });
      try {
        await (dependencies.diagnostics ?? diagnostics()).export();
        userMessage.replaceText("WhisperBridge diagnostics were exported locally.");
        status.setState({ status: "done", text: "Local diagnostics exported" });
        return userMessage;
      } catch {
        status.setState({ status: "canceled", text: "Diagnostics export failed" });
        throw new Error("WhisperBridge could not export local diagnostics.");
      }
    }

    const audioFiles = userMessage.getFiles(ctl.client).filter(isSupportedAudio);
    if (audioFiles.length === 0) return userMessage;
    if (audioFiles.length > 1) {
      throw new Error("Attach one audio file per prompt so each transcript stays clearly identified.");
    }

    const audioFile = audioFiles[0];
    validateAudio(audioFile);
    const directive = parseDirective(originalText);
    const instruction = directive?.instruction ?? originalText;
    const config = ctl.getPluginConfig(configSchematics);
    const history = await ctl.pullHistory();
    const globalSettings = directive?.kind === "resetGlobal"
      ? { version: 2 as const }
      : await dependencies.loadGlobalSettings();
    const settings = resolveSettings({
      directive,
      history: latestHistorySettings(history
        .getMessagesArray()
        .filter(message => message.getRole() === "user")
        .map(message => message.getText())),
      ui: {
        model: config.get("model"),
        preset: config.get("preset"),
        recipe: config.get("recipe"),
        language: config.get("language"),
        filename: config.get("filename"),
        diarization: config.get("diarization")
      },
      global: globalSettings
    });
    const selectedModel = modelByID(settings.modelID);
    if (!selectedModel || !selectedModel.available) {
      throw new Error(selectedModel?.unavailableReason ?? "The selected speech model is unavailable.");
    }
    const configuredLanguage = settings.language;
    if (!supportsLanguage(selectedModel, configuredLanguage)) {
      throw new Error(
        `${selectedModel.displayName.split(" · ")[0]} does not support the selected language. ` +
        "Choose Detect automatically or a compatible speech model."
      );
    }
    if (selectedModel.engine !== "whisperCpp" &&
        ((settings.strategy ?? "greedy") !== "greedy" || (settings.beamSize ?? 5) !== 5 || (settings.greedyBestOf ?? 5) !== 5 || settings.initialPrompt !== undefined)) {
      throw new Error(`${selectedModel.displayName.split(" · ")[0]} does not support Whisper advanced decoding. Use the Balanced preset or choose a Whisper model.`);
    }
    if (settings.timestampGranularity === "word" && selectedModel.engine !== "whisperCpp" && selectedModel.engine !== "nemotron") {
      throw new Error(`${selectedModel.displayName.split(" · ")[0]} does not provide verified word timing. Use segment timestamps or choose Whisper or Nemotron.`);
    }
    const helperLanguage = configuredLanguage === "auto" && !selectedModel.automaticLanguageDetection
      ? selectedModel.languages[0]
      : configuredLanguage;
    const status = ctl.createStatus({ status: "loading", text: "Preparing WhisperBridge…" });
    const diagnosticRecorder = dependencies.diagnostics ?? diagnostics();
    const operationID = randomUUID();
    const startedAt = performance.now();
    const diagnosticModel = diagnosticModelIdentifier(selectedModel.id);
    const diagnosticEngine = diagnosticEngineIdentifier(selectedModel.engine);
    recordDiagnostic(diagnosticRecorder, {
      component: "plugin", eventCode: "operation_started", operationID,
      modelID: diagnosticModel, engineID: diagnosticEngine
    });

    try {
      const audioPath = await audioFile.getFilePath();
      if (settings.timeRange || selectedModel.maximumDurationSeconds) {
        const duration = await dependencies.inspectAudioDuration!(audioPath);
        if (settings.timeRange && settings.timeRange.end > duration + 0.001) throw new Error(`The selected end time is beyond this recording's ${duration.toFixed(1)} second duration.`);
        const selectedDuration = settings.timeRange ? settings.timeRange.end - settings.timeRange.start : duration;
        if (selectedModel.maximumDurationSeconds && selectedDuration > selectedModel.maximumDurationSeconds) {
          throw new Error("Nemotron accepts at most one hour of audio. Select a shorter range or another model.");
        }
      }
      let diarizationModelDirectory: string | undefined;
      if (settings.diarization && selectedModel.engine !== "nemotron") {
        const installed = await dependencies.isDiarizationModelInstalled(DIARIZATION_MODEL, ctl.abortSignal);
        const explicitlyAccepted = (directive?.kind === "chat" || directive?.kind === "global") && directive.update.diarization === true;
        if (!installed && !explicitlyAccepted && !await dependencies.hasDiarizationConsent()) {
          const sizeMB = (DIARIZATION_MODEL.files.reduce((total, file) => total + file.sizeBytes, 0) / 1_000_000).toFixed(1);
          const destination = storedModelDirectory(DIARIZATION_MODEL);
          throw new Error(
            `Automatic speaker detection needs a verified ${sizeMB} MB CC BY 4.0 model stored locally at ${destination}. ` +
            "Resend this audio with '/wb diarize=on' to confirm the download, or '/wb diarize=off' to continue without speaker labels."
          );
        }
        diarizationModelDirectory = await dependencies.ensureDiarizationModel(
          DIARIZATION_MODEL,
          ctl.abortSignal,
          fraction => status.setState({ status: "loading", text: `Downloading speaker detection… ${Math.round(fraction * 100)}%` })
        );
        if (!installed && explicitlyAccepted) await dependencies.recordDiarizationConsent();
      }
      const modelDirectory = await dependencies.ensureModel(selectedModel, ctl.abortSignal, fraction => {
        status.setState({
          status: "loading",
          text: `Downloading ${selectedModel.displayName.split(" · ")[0]}… ${Math.round(fraction * 100)}%`
        });
      });
      const result = await dependencies.runHelper(
        audioPath,
        selectedModel,
        modelDirectory,
        helperLanguage,
        ctl.abortSignal,
        progress => status.setState({ status: "loading", text: statusText(progress) }),
        undefined,
        {
          timeRange: settings.timeRange,
          timestampGranularity: settings.timestampGranularity ?? "segment",
          diarization: settings.diarization,
          diarizationModelDirectory,
          decodingOptions: {
            strategy: settings.strategy ?? "greedy", beamSize: settings.beamSize ?? 5,
            greedyBestOf: settings.greedyBestOf ?? 5, patience: settings.patience ?? 1,
            temperature: settings.temperature ?? 0, temperatureIncrement: settings.temperatureIncrement ?? 0.2,
            initialPrompt: settings.initialPrompt, noSpeechThreshold: settings.noSpeechThreshold ?? 0.6,
            logProbabilityThreshold: settings.logProbabilityThreshold ?? -1
          },
          library: settings.saveToLibrary ? { enabled: true, dataDirectory: dataDirectory(), title: audioFile.name.replace(/\.[^.]+$/, "") } : { enabled: false }
        },
        event => {
          if (event.stageCode !== undefined) {
            recordDiagnostic(diagnosticRecorder, {
              component: "helper", eventCode: "stage_changed", operationID,
              modelID: diagnosticModel, engineID: diagnosticEngine, stageCode: event.stageCode
            });
          } else if (event.outcome !== undefined) {
            recordDiagnostic(diagnosticRecorder, {
              severity: event.outcome === "failed" ? "error" : event.outcome === "cancelled" ? "warning" : "info",
              component: "helper",
              eventCode: event.outcome === "succeeded" ? "operation_completed" :
                event.outcome === "cancelled" ? "operation_cancelled" : "operation_failed",
              operationID, modelID: diagnosticModel, engineID: diagnosticEngine,
              outcome: event.outcome, errorCode: event.outcome === "failed" ? event.errorCode : undefined,
              durationMs: event.durationMs
            });
          }
        }
      );

      const transformed = formatPrompt(
        instruction,
        formatStructuredTranscript(result, settings),
        audioFile.name,
        settings
      );
      await dependencies.validateContext(ctl, transformed, history);
      if (directive?.kind === "global") await dependencies.saveGlobalSettings(directive.update);
      if (directive?.kind === "resetGlobal") await dependencies.saveGlobalSettings(null);
      userMessage.consumeFiles(ctl.client, file => file.identifier === audioFile.identifier);
      userMessage.replaceText(transformed);
      status.setState({ status: "done", text: "Audio transcribed locally" });
      recordDiagnostic(diagnosticRecorder, {
        component: "plugin", eventCode: "operation_completed", operationID,
        modelID: diagnosticModel, engineID: diagnosticEngine, outcome: "succeeded",
        durationMs: performance.now() - startedAt
      });
      return userMessage;
    } catch (error) {
      if (ctl.abortSignal.aborted) {
        status.setState({ status: "canceled", text: "Transcription canceled" });
        recordDiagnostic(diagnosticRecorder, {
          severity: "warning", component: "plugin", eventCode: "operation_cancelled", operationID,
          modelID: diagnosticModel, engineID: diagnosticEngine, outcome: "cancelled",
          durationMs: performance.now() - startedAt
        });
        throw new Error("Transcription was cancelled.");
      }
      status.setState({ status: "canceled", text: "WhisperBridge needs attention" });
      recordDiagnostic(diagnosticRecorder, {
        severity: "error", component: "plugin", eventCode: "operation_failed", operationID,
        modelID: diagnosticModel, engineID: diagnosticEngine, outcome: "failed", errorCode: "unknown",
        durationMs: performance.now() - startedAt
      });
      throw error;
    }
  };
}

export const preprocess = createPreprocessor();
