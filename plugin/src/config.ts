import { createConfigSchematics } from "@lmstudio/sdk";
import { AVAILABLE_MODELS, LANGUAGE_OPTIONS } from "./modelCatalog";
import { INHERIT_SETTING } from "./settings";

const commonModelIDs = [
  "whisper-base-multilingual",
  "whisper-tiny-multilingual",
  "whisper-large-v3-turbo-q5",
  "whisper-small-multilingual"
] as const;
const commonModelIDSet = new Set<string>(commonModelIDs);
const commonModels = commonModelIDs.flatMap(id => {
  const model = AVAILABLE_MODELS.find(candidate => candidate.id === id);
  return model ? [model] : [];
});
const otherModels = AVAILABLE_MODELS.filter(model => !commonModelIDSet.has(model.id));

export const configSchematics = createConfigSchematics()
  .field(
    "model",
    "select",
    {
      displayName: "Speech model",
      subtitle: "Common choices first: Base 148 MB, Tiny 78 MB, Turbo Q5 574 MB, and Small 488 MB. Approximate memory is shown. Disable bundled RAG in audio chats.",
      options: [
        { value: INHERIT_SETTING, displayName: "Use WhisperBridge default" },
        ...commonModels.map(model => ({ value: model.id, displayName: model.displayName })),
        ...otherModels.map(model => ({ value: model.id, displayName: model.displayName }))
      ]
    },
    INHERIT_SETTING
  )
  .field(
    "preset",
    "select",
    {
      displayName: "Transcription effort",
      subtitle: "Sets Whisper decoding effort. Actual speed and recognition quality vary by recording and Mac.",
      options: [
        { value: INHERIT_SETTING, displayName: "Use WhisperBridge default" },
        { value: "fast", displayName: "Fast · greedy, best-of 1" },
        { value: "balanced", displayName: "Balanced · greedy, best-of 5" },
        { value: "accurate", displayName: "Beam search · higher decoding effort" }
      ]
    },
    INHERIT_SETTING
  )
  .field(
    "recipe",
    "select",
    {
      displayName: "Output recipe",
      subtitle: "Adds a concise summary, action list, or email draft instruction. The original transcript stays visible in chat history.",
      options: [
        { value: INHERIT_SETTING, displayName: "Use WhisperBridge default" },
        { value: "none", displayName: "No recipe" },
        { value: "summary", displayName: "Summarize" },
        { value: "action-items", displayName: "Extract action items" },
        { value: "draft-email", displayName: "Draft an email" }
      ]
    },
    INHERIT_SETTING
  )
  .field(
    "language",
    "select",
    {
      displayName: "Spoken language",
      subtitle: "Automatic detection works for most recordings.",
      options: [
        { value: INHERIT_SETTING, displayName: "Use WhisperBridge default" },
        ...LANGUAGE_OPTIONS
      ]
    },
    INHERIT_SETTING
  )
  .field(
    "filename",
    "select",
    {
      displayName: "Include source filename",
      subtitle: "Add the recording name above the transcript.",
      options: [
        { value: INHERIT_SETTING, displayName: "Use WhisperBridge default" },
        { value: "include", displayName: "Include filename" },
        { value: "omit", displayName: "Omit filename" }
      ]
    },
    INHERIT_SETTING
  )
  .field(
    "diarization",
    "select",
    {
      displayName: "Detect speakers",
      subtitle: "Automatically label different speakers. The verified local model is about 23 MB.",
      options: [
        { value: INHERIT_SETTING, displayName: "Use WhisperBridge default" },
        { value: "on", displayName: "Detect speakers" },
        { value: "off", displayName: "Do not detect speakers" }
      ]
    },
    INHERIT_SETTING
  )
  .build();
