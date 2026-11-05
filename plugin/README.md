# WhisperBridge LM Studio plugin

WhisperBridge is a prompt preprocessor for LM Studio. Attach one WAV, MP3, M4A, AAC, or FLAC file to a chat and select Send. The plugin transcribes the file locally and replaces the attachment with a clearly delimited transcript before the selected language model runs.

After installation, open a Chat and use the **Integrations** panel in the right sidebar (hammer icon) to enable `paladinv/whisperbridge` for that chat. **Settings → Integrations → Tool Call Confirmation** only manages approval rules for model-callable tools, so WhisperBridge is not listed there.

For a first transcription, attach one audio file, keep the default multilingual model, type an instruction such as “Summarize this recording,” and select **Send**. The first send downloads and verifies the speech model; the plugin shows download and transcription progress. Audio is processed locally. If the first download is interrupted, send the same prompt again to retry.

## Choose a speech model

Open the chat's **Integrations** panel and enable WhisperBridge. When LM Studio renders plugin settings, choose the speech model, transcription effort, output recipe, language, filename behavior, and speaker detection there. LM Studio 0.4.23 and 0.4.24 have a [host UI bug](https://github.com/lmstudio-ai/lmstudio-bug-tracker/issues/2365) that hides those fields. On affected builds, use a `/wb` command on the first line of an audio prompt instead:

```text
/wb model=better language=auto filename=on recipe=summary
Summarize this recording.
```

WhisperBridge removes the command before the language model sees the instruction. Later audio messages in that chat inherit the selected settings. The completed message shows the model, language, filename behavior, and recipe that were used. When LM Studio displays plugin configuration fields, the default Base model, smaller Tiny model, Large v3 Turbo Q5, and Small model appear first; the rest of the catalog follows. Download sizes and estimated memory use are listed in each choice.

Automatic anonymous speaker detection is enabled by default. On first use, the plugin reports the computed 21.6 MB size, CC BY 4.0 license, and local destination without consuming the attachment. Resend the same audio with `/wb diarize=on` to confirm and download, or `/wb diarize=off` to transcribe without speaker labels. Later jobs reuse the verified assets offline and remain individually overridable.

| Model value | Profile |
| --- | --- |
| `everyday` | Whisper Base Multilingual; default |
| `smallest` | Whisper Tiny Multilingual |
| `better` | Whisper Small Multilingual (legacy alias) |
| `best` | Whisper Large v3 Turbo Q5 (legacy alias) |
| `fast-english` | Moonshine Tiny; English only |
| `european` | Parakeet TDT 0.6B v3 |
| `high-accuracy` | Cohere Transcribe 2B (legacy alias) |
| `granite` | Granite 4.0 Speech |
| `nemotron` | Nemotron 3.5 Transcribe IQ4_NL; 32 GB Mac, 21.35 GB download; release gated |

Every available model ID from the project model catalog is also accepted, including all larger Whisper variants. Use ISO language codes such as `en`, `fr`, `de`, `es`, `pt`, or `ja`; use `auto` for automatic detection. Set `filename=on` or `filename=off`.

Nemotron is cataloged but currently unavailable through `/wb` and the selector pending a verified native app build and LM Studio attachment workflow. Its implementation runs through the bundled local NeMo-Speech.cpp runtime, accepts up to one hour of audio, and uses its own speaker and word-timing heads. Once enabled, `/wb model=nemotron timestamps=word` requests word timing; `diarize=off` omits speaker labels. It does not need the separate FluidAudio speaker download.

The **Transcription effort** setting and `preset=` command control Whisper decoding: `fast` uses greedy best-of 1, `balanced` uses greedy best-of 5, and `accurate` uses beam search. They do not guarantee a particular speed or recognition quality, and non-Whisper models use their engine defaults.

Choose an optional output recipe with `recipe=summary`, `recipe=action-items`, or `recipe=draft-email`; `recipe=none` disables it. Recipes add a bounded instruction to the sent message, keep the user's own request, and leave the original transcript unchanged between transcript markers. LM Studio stores the transformed message in chat history, where the exact recipe and transcript are visible. The current preprocessor hook cannot show a draft preview before the first inference.

For a local comparison on a licensed fixture with an adjudicated reference, run `npm run benchmark:presets -- <fixture.wav> <reference.txt>`. The tool verifies the selected Whisper model against its pinned SHA-256, alternates the three presets, and saves timing and word-error measurements under `.build-artifacts/preset-benchmarks/`. A single-fixture result is engineering evidence only; release recommendations require the multilingual corpus and hardware matrix in [`../qa/PLAN.md`](../qa/PLAN.md).

For the release corpus, prepare a JSON manifest inside `.build-artifacts/` with `version: 1`, a dataset `name`, `source`, SPDX-style `license`, `referencesAdjudicated`, and an `items` array containing each fixture's `id`, workspace-relative `audio` and `reference` paths, ISO `language`, and anonymous `speakerID`. Keep audio, reference files, and cached models under `.build-artifacts/`. Then run:

```sh
npm run benchmark:corpus -- .build-artifacts/benchmarks/corpus.json --runs 3
```

The corpus runner evaluates all three Whisper decoding presets and the native defaults for selected non-Whisper models. Use repeated `--model MODEL_ID` options to compare models; for more than one model, arrange each verified revision under `.build-artifacts/benchmark-models/<model-id>/<revision>/` or provide its exact root with `--model-root MODEL_ID=PATH`. The JSON report contains fixture/model hashes, aggregate WER or Japanese CER by language, median runtime, real-time factor, catalog download/memory estimates, and helper peak RSS when the packaged helper reports it. It marks whether QA's minimum English/French/Japanese duration and speaker counts are met. A small or non-adjudicated corpus remains exploratory evidence.

## Local diagnostics

WhisperBridge keeps a bounded, local-only diagnostic log for seven days (maximum 5 MiB). It records allowlisted stage codes, outcomes, versions, and coarse timings only—never audio, transcripts, prompts, filenames, paths, clipboard data, raw errors, or helper stderr—and it is never uploaded.

Send the exact command `/wb diagnostics export` with no attachment to create a validated JSON export in WhisperBridge's local plugin data directory. The plugin/helper export is separate from Transcript Studio's **Diagnostics → Export Diagnostics…** command because their sandbox storage is intentionally isolated.

Larger Whisper model IDs: `whisper-small-q5`, `whisper-small-q8`, `whisper-small-english-q5`, `whisper-small-english-q8`, `whisper-small-english`, `whisper-medium-multilingual`, `whisper-medium-q5`, `whisper-medium-q8`, `whisper-medium-english-q5`, `whisper-medium-english-q8`, `whisper-medium-english`, `whisper-large-v1-multilingual`, `whisper-large-v2-multilingual`, `whisper-large-v2-q5`, `whisper-large-v2-q8`, `whisper-large-v3-multilingual`, `whisper-large-v3-q5`, `whisper-large-v3-turbo-full`, and `whisper-large-v3-turbo-q8`.

| Command | Effect |
| --- | --- |
| `/wb model=better` | Change this chat, starting with the attached audio |
| `/wb preset=fast`, `balanced`, or `accurate` | Change Whisper decoding effort for this chat |
| `/wb recipe=summary`, `action-items`, or `draft-email` | Add an output instruction while retaining the exact original transcript in the sent message |
| `/wb diarize=on` or `/wb diarize=off` | Enable or bypass automatic speaker labels for this chat/job |
| `/wb default model=best` | Save the application-wide default and apply it now |
| `/wb reset` | Make this chat inherit current defaults |
| `/wb default reset` | Clear application-wide saved defaults |

Commands are accepted only with an audio attachment. Text-only prompts are never treated as WhisperBridge commands. Choosing a model starts no network activity by itself; its verified download begins as part of that audio Send.

Disable LM Studio's bundled RAG integration for chats where you attach audio, or place WhisperBridge before RAG if ordering controls are available. Current beta versions may otherwise attempt document retrieval on the audio before WhisperBridge runs, adding delay and irrelevant context. WhisperBridge cannot change another integration's enabled state or execution order through the current plugin API.

The plugin preprocesses the prompt after you select **Send**, so the transcript and optional recipe are added to the sent message and chat history but cannot be reviewed before that model request. For review before a model request, use Transcript Studio to edit the transcript and then select **Copy for LM Studio**.

The current source package targets Apple silicon Macs. End users should install a packaged release through LM Studio. Development installation is documented in [`../docs/PLUGIN_DEVELOPMENT.md`](../docs/PLUGIN_DEVELOPMENT.md).
