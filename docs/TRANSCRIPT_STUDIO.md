# Transcript Studio architecture

WhisperBridge is a hybrid product. The LM Studio plugin remains the fast audio-to-prompt path. The native SwiftUI Transcript Studio owns long-lived transcripts, audio playback, search, editing, speaker correction, and exports because LM Studio does not currently expose a custom editor panel to plugins.

## Multitrack audio studio

Transcript Studio stores audio edits as a validated `AudioTimeline` rather than rewriting source media. A project contains deduplicated sources, ordered tracks and clips, semantic transformations, voice-processing chains, markers, loop state, and transcript anchors. Playback creates its `AVAudioEngine` graph only when requested; offline rendering streams bounded chunks and writes to a unique partial destination before the final atomic move.

The speech chain is source trim/reverse/time/pitch, clip gain and fades, track gate/de-esser/EQ/compressor, track volume/pan, and master limiting. Mix and stem delivery uses native WAV, AIFF, and M4A encoders. Waveform peaks use a source-and-resolution keyed bounded cache; neither PCM nor waveform arrays are retained in undo entries.

Transcript anchors relate segments to track, clip, source time, and timeline time. Structural edits retime precise segments and word timestamps. Content-changing edits such as reverse or removing speech mark only affected ranges stale so they can be retranscribed without replacing unaffected text.

`.whisperbridge` format v2 stores multiple chunked media assets. Version-one projects open as one track and one clip and remain byte-for-byte unchanged until Save; the first save performs a validated atomic migration.

## Storage

`WhisperBridgeCore.TranscriptStore` owns `library-v1.sqlite3`, enables WAL, foreign keys, a five-second busy timeout, and transactional saves. It stores transcripts, managed audio, speakers, segments, words, decoding settings, and legacy archive metadata. FTS5 indexes active presentation text and speaker names. Search returns bounded snippets and never audio bytes or private filesystem paths.

Imported audio is SHA-256 addressed under `library/audio/<digest>.<extension>`. A copy is written to a unique partial path, hashed again, and atomically moved into place. Identical recordings share one asset. SQLite records are saved only after the audio copy and transcript succeed.

## Library management

The Library provides the same management actions from row context menus and the main Library actions menu. Entries support Open, Close, Rename, Duplicate, Favorite/Unfavorite, Get Info, Reveal Managed Audio, Export, and Move to Trash. Multi-selection supports duplicate, favorite changes, export, trash, restore, and permanent deletion. Search, filtering, and sorting operate on lightweight indexed summaries rather than loading transcript bodies or audio; the default active view is sorted by most recently modified, while Favorites and Trash are explicit scopes.

Rename changes only the Library display name. It trims surrounding whitespace, accepts 1–200 characters, and allows duplicate display names. It never renames a source recording, exported file, `.tst` archive, or `.whisperbridge` project. Duplicate creates independent transcript, speaker, segment, and word identifiers while retaining the deduplicated managed-audio reference, so either copy can be edited without changing the other.

Closing an unchanged entry requires confirmation. Closing an entry with document changes offers **Save & Close**, **Revert & Close**, and **Cancel**. Revert restores the session-opening transcript, speakers, edits, reader state, and Library metadata even if background autosave has occurred. For an opened `.whisperbridge` file, Save or Revert also applies to that project as chosen; ordinary Library rename, favorite, trash, and delete actions never modify or delete external project files or previous exports. A save or revert failure leaves the entry open. Moving the active entry to Trash first completes this close flow and then clears playback, waveform, selection, and project scope.

Trash is reversible until **Delete Permanently** or **Empty Trash** is confirmed. Active searches exclude trashed entries, while Trash search is scoped to them. Permanent deletion removes the transcript and its owned speakers, segments, words, and search-index rows transactionally. Managed audio remains while any active or trashed transcript references it and is removed only after its final Library reference is permanently deleted. Original source recordings and user-selected exports remain untouched.

**More → Privacy & Storage** explains the local Library and LM Studio chat history separately. Trash retention defaults to **Keep until I empty Trash**. Choosing 30 or 90 days requires confirmation and permanently removes only trashed entries older than the selected period; active entries, exported files, saved projects, and LM Studio messages are unaffected. The app applies the selected cleanup during launch and when the setting changes.

Bulk export asks for one format and one destination folder, exports selected entries serially away from the main thread, and reports progress, cancellation, and per-entry failures. Existing files are never overwritten; collision-safe filenames are derived from the Library display names.

Dropping multiple supported recordings onto Transcript Studio adds them to a serial queue. Queued jobs can be reordered or removed; active jobs can be cancelled; failed or cancelled jobs can be retried. The queue stores source bookmarks and job state in the private local application-support directory. After a restart, unfinished work is marked **Interrupted** and waits for the user to resume it. If macOS can no longer resolve a source bookmark or the recording has moved, **Locate Source…** lets the user choose the recording again. A job ID is committed with its Library transcript so a restart in the narrow interval before queue cleanup will not transcribe the same completed job again. Completed transcripts remain separate Library records. Whisper decoding responds to the cancellation token during inference. MLX generation is synchronous in the current runtime, so a cancelled MLX job discards its output when that generation call returns; later queued jobs then continue.

Recognition output remains in `rawText`. User edits, deleted segments, speaker assignments, and filler visibility are stored separately. Hiding fillers uses a conservative standalone list and does not destroy timing or raw text.

## Local diarization

FluidAudio 0.15.5 is pinned in `project.yml`. Speaker detection is enabled by default with a per-job toggle. On first use, Transcript Studio shows the computed download size, CC BY 4.0 license, and storage location and offers **Download and Continue**, **Continue Without Speakers**, or **Cancel**. The model manager can later download or remove the assets. The feature is gated to macOS 15 or newer because FluidAudio documents a Core ML crash risk on macOS 14.

WhisperBridge installs only the 21 files in its immutable manifest, pinned to repository revision `1ed7a662fdc7109e36d822db793ee6eebdaf8594`. Installation hashes every staged file and activates it atomically. Routine availability checks read the verification receipt and file metadata; a changed timestamp triggers hashing only for that file. UI rendering never opens Core ML bundles.

Verified assets belong at:

```text
~/Library/Application Support/LM Studio/WhisperBridge/models/fluid-audio-diarization/1ed7a662fdc7109e36d822db793ee6eebdaf8594/
└── speaker-diarization-coreml/
```

The required compiled bundles inside `speaker-diarization-coreml/` are `Segmentation.mlmodelc`, `FBank.mlmodelc`, `Embedding.mlmodelc`, and `PldaRho.mlmodelc`, plus `plda-parameters.json`. FluidAudio is forced into offline mode before loading, so missing files cannot trigger an implicit download or host-global cache write. Inference reuses the already-decoded 16 kHz samples off the main actor and uses the meeting-oriented `0.7` clustering threshold to reduce merged speakers. When word timing is available, transcript segments are split at detected speaker changes; otherwise a sorted sweep assigns each segment to the speaker with greatest aggregate overlap and flags real multi-speaker overlap. Names follow first appearance. Range retranscription maps clusters back to prior identities by temporal overlap, preserving renamed speakers; native speaker-tagged model output takes precedence over a second diarizer. Three-or-more adjacent substantive segments containing the same normalized sentence are treated as a decoder loop and collapsed conservatively, while one or two repetitions are retained.

## Protocol v3

The helper accepts v1 and v2 requests for compatibility and adds v3 fields for a time range, timestamp granularity, diarization, decoder options, and explicit library saving. An omitted `diarization` field remains false for older callers; current callers send their resolved value. Results contain duration, normalized text, segments, optional word timing, speakers, overlap flags, detected language, and the saved transcript ID.

`search_transcripts` and `get_transcript_excerpt` use protocol-v3 read-only operations. Responses are capped and contain no audio or local paths.

The native reader searches every text occurrence and supports quoted phrases, `*` and `?` wildcards, exclusions with `-`, uppercase `OR`, case matching, and whole-word matching. Results wrap through Previous/Next in the displayed order and select the exact active range. Segment filters cover speakers, favorites, deletion state, overlap, approximate timing, and the selected time range; presentation-only sorting supports time, speaker, duration, and favorites without changing transcript or export order. Search options, filters, and sorting are saved in native projects, while the query itself remains session-only.

## Archive compatibility

## Native project files

**File → Save Project** creates a single `.whisperbridge` project containing the transcript, embedded media, edits, deleted segments, favorites, speakers, translations, decoding settings, and resumable editor state. The versioned SQLite container stores media once; subsequent autosaves transactionally update only the small document and workspace records off the main thread. The internal library remains the recovery store until a project filename is chosen.

Opening a project verifies its schema, bounded payloads, workspace references, SQLite integrity, and embedded-media size and SHA-256 before importing the media into the managed library. Project filenames and contents are never copied into diagnostics.

`.tst` remains the portable STTTTS interchange/export format and is not used for native autosave.

A `.tst` import accepts the STTTTS v1 ZIP shape (`manifest.json`, `transcript.txt`, optional `media/`, optional `exports/`). Export writes `format_version: 3`, `segments.json`, and optional translation tracks. Legacy readers retain transcript/media compatibility while WhisperBridge preserves speakers, words, edits, favorites, timing, decoder settings, and the original audio when available.

Before reading, WhisperBridge rejects absolute or traversal paths, backslashes, symlinks/directories, duplicate entries, excessive entry counts, large individual entries, large expanded archives, and unsafe compression ratios. Imports are staged inside the WhisperBridge data directory and create no partial transcript record.

## Local diagnostics

Transcript Studio records allowlisted operation boundaries, stage codes, outcomes, and coarse timings for local debugging. Collection is enabled by default, stays off the network, runs away from the main thread, expires after seven days, and rotates within a 5 MiB cap. It never records transcript or prompt text, searches, speaker names, clipboard data, filenames or paths, URLs, audio, attachments, raw errors, or helper stderr.

**Diagnostics → Export Diagnostics…** writes a validated, timestamped single-JSON export only after the user chooses a destination. Each event has its capture timestamp, and the document includes its export timestamp in both `exported_at` and the suggested filename. A cancelled or failed export leaves no partial file. The LM Studio plugin/helper maintains and exports its own diagnostics separately; the two stores are not combined because their sandbox roots are intentionally isolated.
