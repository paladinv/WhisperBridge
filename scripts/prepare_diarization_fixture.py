#!/usr/bin/env python3
"""Verify pinned Common Voice clips and assemble a repository-local diarization fixture."""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import wave
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "qa" / "fixtures" / "common-voice-two-speaker.json"


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source",
        type=Path,
        default=ROOT / ".build-artifacts" / "fixtures" / "common-voice-source.parquet",
    )
    args = parser.parse_args()
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    source = args.source.resolve()
    if ROOT not in source.parents or not source.is_file():
        raise SystemExit("The Common Voice shard must be an existing repository-local file.")
    expected = manifest["source"]
    if source.stat().st_size != expected["sizeBytes"] or digest(source) != expected["sha256"]:
        raise SystemExit("The Common Voice source shard does not match the pinned manifest.")

    try:
        import pyarrow.parquet as parquet
        rows = parquet.read_table(source, columns=["audio"]).to_pylist()
    except ImportError:
        # The pinned clips are also kept locally after first provisioning. Their
        # individual hashes bind this path to the same manifest rows.
        rows = None
    fixture_root = ROOT / ".build-artifacts" / "fixtures"
    source_root = fixture_root / "common-voice-sources"
    source_root.mkdir(parents=True, exist_ok=True)
    converted: list[Path] = []
    for clip in manifest["clips"]:
        mp3 = source_root / f"speaker-{clip['speaker'].lower()}.mp3"
        wav = source_root / f"speaker-{clip['speaker'].lower()}.wav"
        if rows is not None:
            audio = rows[clip["row"]]["audio"]
            encoded = bytes(audio["bytes"])
            if audio["path"] != clip["path"] or hashlib.sha256(encoded).hexdigest() != clip["sha256"]:
                raise SystemExit(f"Pinned clip {clip['speaker']} does not match the source shard.")
            mp3.write_bytes(encoded)
        elif not mp3.is_file() or digest(mp3) != clip["sha256"]:
            raise SystemExit(f"Pinned local clip {clip['speaker']} is unavailable or failed its SHA-256 check.")
        subprocess.run(
            ["ffmpeg", "-nostdin", "-y", "-loglevel", "error", "-i", str(mp3), "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", str(wav)],
            cwd=ROOT,
            check=True,
        )
        converted.append(wav)

    frames: list[bytes] = []
    durations: list[float] = []
    params = None
    for wav in converted:
        with wave.open(str(wav), "rb") as reader:
            current = reader.getparams()
            if current.framerate != 16000 or current.nchannels != 1 or current.sampwidth != 2:
                raise SystemExit("A converted Common Voice clip has an unexpected PCM format.")
            params = current
            frames.append(reader.readframes(current.nframes))
            durations.append(current.nframes / current.framerate)
    silence = b"\0" * int(manifest["assembly"]["silenceSeconds"] * 16000) * 2
    output = ROOT / manifest["assembly"]["output"]
    reference_intervals: list[dict[str, float | str]] = []
    cursor = 0.0
    with wave.open(str(output), "wb") as writer:
        writer.setnchannels(1)
        writer.setsampwidth(2)
        writer.setframerate(16000)
        for _ in range(manifest["assembly"]["alternatingRepetitions"]):
            for clip, frame, duration in zip(manifest["clips"], frames, durations, strict=True):
                writer.writeframes(frame)
                reference_intervals.append({"start": cursor, "end": cursor + duration, "speaker": clip["speaker"]})
                cursor += duration
                writer.writeframes(silence)
                cursor += manifest["assembly"]["silenceSeconds"]
    reference_path = ROOT / manifest["assembly"]["referenceOutput"]
    reference_path.parent.mkdir(parents=True, exist_ok=True)
    reference_path.write_text(
        json.dumps({"version": 1, "intervals": reference_intervals}, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps({
        "output": str(output.relative_to(ROOT)),
        "reference": str(reference_path.relative_to(ROOT)),
        "sizeBytes": output.stat().st_size,
        "sha256": digest(output),
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
