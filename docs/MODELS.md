# Speech model catalog

WhisperBridge stores a prompt-selected model choice in the resulting LM Studio chat history and can save application-wide defaults in `settings-v2.json` beside its model store. Existing `settings-v1.json` model, language, and filename choices migrate on read. Changing a selection does not download anything. The audio Send validates language and disk space, downloads only the declared files into a staging directory, verifies their sizes and SHA-256 hashes, writes a revision receipt, atomically activates the model, transcribes, and exits the helper. A verified local model is reusable offline and across chats. LM Studio's native selector remains registered for use after [host bug #2365](https://github.com/lmstudio-ai/lmstudio-bug-tracker/issues/2365) is fixed.

## Available profiles

| Family | Selectable checkpoints | Language behavior | Approximate download | License |
| --- | --- | --- | ---: | --- |
| Whisper | Tiny Multilingual; Base Multilingual; Small English and Multilingual in Q5, Q8, and full; Medium English and Multilingual in Q5, Q8, and full; Large v1 full; Large v2 Q5/Q8/full; Large v3 Q5/full; Large v3 Turbo Q5/Q8/full | Automatic detection and 99-language selection for multilingual weights; English-only weights reject other explicit languages before download | 78 MB–3.10 GB | MIT |
| Moonshine | Tiny | English only | 110 MB | MIT |
| Parakeet | TDT 0.6B v3 MLX 8-bit | 25 European languages with detection | 909 MB | CC BY 4.0 |
| Cohere | Transcribe 2B MLX 4-bit | Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish, Vietnamese | 1.51 GB | Apache 2.0 |
| Granite | Granite 4.0 1B Speech MLX 5-bit | English, French, German, Spanish, Portuguese, Japanese | 2.23 GB | Apache 2.0 |

Whisper Base Multilingual is the default. Q5 uses the least disk and memory within a Whisper size tier; Q8 trades more space for fidelity; full weights use the most space. Large v3 Turbo Q5 is a larger multilingual choice that needs less storage than the 3.1 GB full checkpoint. Recognition quality varies with language, recording, and audio conditions; the catalog has not passed the full licensed-corpus comparison needed to promise an accuracy ranking.

Nemotron 3.5 Transcribe 30B-A4B GGUF AD-IQ4_NL is recorded in the catalog with automatic detection and 40 named languages, a 21.35 GB download, and OpenMDW-1.1 licensing. It remains unavailable for selection until the native app and LM Studio attachment workflow pass the release gate.

Where LM Studio exposes plugin configuration, common choices appear first: Base, Tiny, Large v3 Turbo Q5, and Small. Every entry shows its approximate download and peak-memory requirements; the full selectable catalog follows. Use the [preset benchmark tool](../plugin/README.md) with a licensed fixture and human reference before making model or decoding-quality recommendations.

## Pinned runtime and model sources

- `whisper.cpp` runtime: v1.9.1, commit `f049fff95a089aa9969deb009cdd4892b3e74916`.
- `mlx-audio-swift`: 0.1.3, commit `d302a5c6080d2bb97bae38c7418f82abb76013b6`.
- `NeMo-Speech.cpp`: macOS arm64 Metal release v0.3.0, archive SHA-256 `2b972ed8b5dba07492212acf8cb75cbf34ecb141198ffa1997febe84b7c4d9ed`. The executable and runtime libraries are bundled under `Vendor/nemo-speech` and copied into both distributions.
- Whisper GGML files: `ggerganov/whisper.cpp` revision `5359861c739e955e79d9a303bcbc70fb988958b1`.
- Moonshine Tiny: revision `390624ed33d594443aa4aa221f5b9f283b545b5a`.
- Parakeet MLX 8-bit: revision `c890f9db34cd0b273cf5f47eab068e32e72cc868`.
- Cohere MLX 4-bit: revision `104bc4391b5b1a12b040859793d7148525e1a08c`.
- Granite MLX 5-bit: revision `371e6922faffba916e983e9c083049ad44536e94`.
- Atomic Chat Nemotron GGUF IQ4_NL decoder and F16 encoder: revision `dbd06c5cad7a2f33c8e06be2fb3ef814dbd9aa59`. Only the two required GGUF files are downloaded.

The authoritative required-file sizes and SHA-256 values are in [`plugin/src/modelCatalog.ts`](../plugin/src/modelCatalog.ts). Only those runtime files are downloaded; model cards, demos, samples, and alternative weights are excluded.

Nemotron requires at least 32 GB unified memory and accepts at most one hour of audio per job. It uses its bundled speaker branch and CTC word aligner when speaker detection or word timestamps are requested, so its jobs do not download the separate FluidAudio speaker model. If alignment fails, the transcript remains available with approximate timing. The GGUF conversion is by Atomic Chat; accuracy and peak memory on supported Macs require real-device verification before a release claim.

## Speaker detection model

Automatic speaker detection uses FluidInference's `speaker-diarization-coreml` at immutable revision `1ed7a662fdc7109e36d822db793ee6eebdaf8594`. The native manifest is `Sources/WhisperBridge/Resources/diarization-model.json`; the plugin mirror is `plugin/src/diarizationModel.ts`. Together they declare only four compiled Core ML bundles and `plda-parameters.json` (21 nested files, 21,599,417 bytes), each with an exact SHA-256 hash. The assets are CC BY 4.0 and attributed to Fluid Inference and the documented upstream projects.

Detection defaults on. Transcript Studio presents a modal confirmation before the first download. The plugin SDK has no modal API, so an unconfirmed first audio message stays untouched and asks the user to resend with `/wb diarize=on`; `/wb diarize=off` proceeds without model access. Transcript Studio offers balanced clustering at `0.7`, fewer clusters at `0.65`, and more clusters at `0.75`. Its transcript reader marks ambiguous assignments for review and leaves them unassigned. Consent and verified receipts are stored locally. Once installed, diarization runs offline.

## Gated adapters

MOSS Transcribe Diarize and Canary-Qwen adapters and catalog metadata are implemented but omitted from the selector. The reviewed MOSS 5-bit conversion fails MLX Audio Swift 0.1.3's VQ-adaptor layout validation. Canary-Qwen's exact 2.5B checkpoint still requires NeMo/PyTorch and has no verified native Swift conversion. They will become selectable only after a compatible pinned checkpoint passes download integrity, real transcription, cancellation, quality, performance, and LM Studio composer gates.

## Storage management

Models live at `~/Library/Application Support/LM Studio/WhisperBridge/models/<model-id>/<revision>/`. Transcript Studio exposes download and removal controls. LM Studio's current declarative plugin configuration does not provide a model-delete action: quit active transcription, remove a complete model-ID directory in Finder, and leave other WhisperBridge directories intact. Selecting that model later downloads and verifies it again.
