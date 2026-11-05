# NeMo-Speech.cpp runtime provenance

- Upstream: https://github.com/NVIDIA/NeMo-Speech.cpp/releases/tag/v0.3.0
- Artifact: `nemo-speech-0.3.0-macos-aarch64-metal.tar.gz`
- Archive SHA-256: `2b972ed8b5dba07492212acf8cb75cbf34ecb141198ffa1997febe84b7c4d9ed`
- Bundled directories: `bin/`, `lib/`, and `share/` from that archive. The last directory includes upstream license and third-party notices.
- The model weights are not bundled. WhisperBridge downloads only the pinned IQ4_NL decoder and F16 encoder after the user selects Nemotron.
