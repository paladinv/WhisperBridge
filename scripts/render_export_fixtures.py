#!/usr/bin/env python3
"""Render generated export fixtures while containing every temporary file in-repo."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / ".codex-artifacts" / "test-runtime" / "exports"
OUTPUT = ROOT / ".codex-artifacts" / "export-render-fcfe09354c0f"
RUNTIME_BIN = Path("/Users/oba/.cache/codex-runtimes/codex-primary-runtime/dependencies/bin/override")


def run(command: list[str], environment: dict[str, str]) -> None:
    subprocess.run(command, cwd=ROOT, env=environment, check=True)


def main() -> int:
    temporary = OUTPUT / "runtime"
    home = OUTPUT / "home"
    office = OUTPUT / "office"
    pages = OUTPUT / "pages"
    for directory in (temporary, home, office, pages):
        directory.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment.update({"TMPDIR": str(temporary), "TEMP": str(temporary), "TMP": str(temporary), "HOME": str(home)})
    soffice = str(RUNTIME_BIN / "soffice")
    rendered = [("native", SOURCE / "transcript.pdf")]
    for kind, source in (("docx", SOURCE / "transcript.docx"), ("xlsx", SOURCE / "transcript.xlsx")):
        destination = OUTPUT / kind
        destination.mkdir(parents=True, exist_ok=True)
        run([soffice, "--headless", f"-env:UserInstallation={(office / kind).resolve().as_uri()}", "--convert-to", "pdf", "--outdir", str(destination), str(source)], environment)
        rendered.append((kind, destination / "transcript.pdf"))
    for kind, source in rendered:
        run([str(RUNTIME_BIN / "pdfinfo"), str(source)], environment)
        run([str(RUNTIME_BIN / "pdftoppm"), "-png", "-r", "144", str(source), str(pages / kind)], environment)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
