#!/usr/bin/env python3
"""Select deterministic WhisperBridge regression groups and register run results."""

from __future__ import annotations

import argparse
import hashlib
import json
import platform
import subprocess
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / ".build-artifacts"


@dataclass(frozen=True)
class Group:
    selectors: tuple[str, ...]
    kind: str = "xctest"
    serial: bool = False


GROUPS: dict[str, Group] = {
    "domain-unit": Group(("WhisperBridgeTests/DomainTests",)),
    "undo-unit": Group((
        "WhisperBridgeTests/DomainTests/testUndoHistoryCoalescesAndPreservesRedo",
        "WhisperBridgeTests/DomainTests/testUndoHistoryCoalescesPersistentPayloadFromFirstBeforeToLatestAfter",
        "WhisperBridgeTests/DomainTests/testUndoHistoryKeepsFailedEntryAndClearsRedoAfterNewWork",
        "WhisperBridgeTests/DomainTests/testUndoHistoryEnforcesEntryAndCostLimits",
        "WhisperBridgeTests/DomainTests/testUndoHistoryBudgetIncludesRedoAndSerializedPayloadBytes",
        "WhisperBridgeTests/DomainTests/testUndoHistoryDropsEntriesWithUntrustedOverflowingCosts",
        "WhisperBridgeTests/DomainTests/testUndoRedoHistoryCanBeSerializedAndRestored",
        "WhisperBridgeTests/DomainTests/testUndoTransactionGroupsActionsAndSerializesOperationsInOrder",
        "WhisperBridgeTests/DomainTests/testUndoTransactionRestoresStateWhenUndoStepFails",
    )),
    "audio-unit": Group(("WhisperBridgeTests/AudioDecoderTests",)),
    "audio-editing-unit": Group(("WhisperBridgeTests/AudioEditingTests",)),
    "transcript-core-unit": Group(("WhisperBridgeTests/TranscriptCoreTests", "WhisperBridgeTests/TranscriptQueryTests")),
    "model-catalog-unit": Group(("WhisperBridgeTests/ModelCatalogTests",)),
    "model-store-unit": Group(("WhisperBridgeTests/ModelStoreTests",)),
    "library-search-unit": Group(("WhisperBridgeTests/TranscriptCoreTests/storeIndexesSearchAndDeduplicatesAudio",)),
    "runtime-dispatch-unit": Group(("WhisperBridgeTests/RuntimeDispatchTests",)),
    "nemotron-unit": Group(("WhisperBridgeTests/NemotronEngineTests",)),
    "media-unit": Group(("WhisperBridgeTests/MediaWorkflowTests",)),
    "export-unit": Group(("WhisperBridgeTests/ExportTests",)),
    "diarization-unit": Group(("WhisperBridgeTests/DiarizationTests",)),
    "diagnostics-unit": Group(("WhisperBridgeTests/DiagnosticsTests",)),
    "project-persistence-unit": Group(("WhisperBridgeTests/ProjectPersistenceTests",)),
    "library-management-unit": Group(("WhisperBridgeTests/LibraryManagementTests",)),
    "ui-reader-smoke": Group(("WhisperBridgeUITests/ReaderSmokeTests",), kind="xcode-ui", serial=True),
    "whisper-smoke": Group(("WhisperBridgeTests/WhisperSmokeTests",), serial=True),
    "diagnostics-performance": Group(("WhisperBridgeTests/DiagnosticsPerformanceTests",), serial=True),
    "undo-performance": Group(("WhisperBridgeTests/PerformanceTests/testUndoHistoryCoalescesTenThousandTextUpdatesWithinBudget",), serial=True),
    "project-persistence-performance": Group(("WhisperBridgeTests/ProjectPersistencePerformanceTests",), serial=True),
    "transcript-reader-performance": Group(("WhisperBridgeTests/TranscriptReaderPerformanceTests",), serial=True),
    "library-management-performance": Group(("WhisperBridgeTests/LibraryManagementPerformanceTests",), serial=True),
    "whisper-performance": Group(("WhisperBridgeTests/PerformanceTests",), serial=True),
    "diarization-performance": Group(("WhisperBridgeTests/DiarizationPerformanceTests",), serial=True),
    "audio-editing-performance": Group(("WhisperBridgeTests/AudioEditingPerformanceTests",), serial=True),
    "plugin-regression": Group(("plugin:test",), kind="node"),
}

GROUPS["full-milestone"] = Group(
    tuple(dict.fromkeys(selector for name, group in GROUPS.items() if name != "full-milestone" for selector in group.selectors)),
    kind="mixed",
    serial=True,
)


def fingerprint() -> str:
    digest = hashlib.sha256()
    patterns = ("*.swift", "*.ts", "*.json", "*.yml", "*.pbxproj", "Package.resolved")
    paths: set[Path] = set()
    for pattern in patterns:
        paths.update(
            path for path in ROOT.rglob(pattern)
            if not ({".codex-artifacts", ".build-artifacts", ".test-artifacts", "node_modules", "xcuserdata"} & set(path.parts))
        )
    for path in sorted(paths):
        digest.update(str(path.relative_to(ROOT)).encode())
        digest.update(path.read_bytes())
    digest.update(platform.platform().encode())
    for command in (("xcodebuild", "-version"), ("swift", "--version")):
        completed = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, check=False)
        digest.update(completed.stdout.encode())
        digest.update(completed.stderr.encode())
    return digest.hexdigest()


def parse_groups(values: list[str]) -> list[str]:
    names = [item for value in values for item in value.split(",") if item]
    unknown = sorted(set(names) - GROUPS.keys())
    if unknown:
        raise SystemExit(f"Unknown test groups: {', '.join(unknown)}")
    return names


def profile(args: argparse.Namespace) -> int:
    names = parse_groups(args.groups)
    requested = tuple(dict.fromkeys(selector for name in names for selector in GROUPS[name].selectors))
    # A suite selector already executes its member selectors. Keep the emitted
    # selection disjoint so accounting cannot count a nested test twice.
    selectors = tuple(
        selector for selector in requested
        if not any(selector.startswith(parent + "/") for parent in requested if parent != selector)
    )
    payload = {
        "profile": args.profile_name,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "fingerprint": fingerprint(),
        "groups": names,
        "selectors": list(selectors),
        "expectedUniqueSelectors": len(selectors),
        "requiresSerialExecution": any(GROUPS[name].serial for name in names),
        "kinds": sorted({GROUPS[name].kind for name in names}),
        "derivedDataPath": str(ARTIFACTS / "test-cache" / "DerivedData"),
    }
    print(json.dumps(payload, indent=2, sort_keys=True))
    return 0


def register(args: argparse.Namespace) -> int:
    source = Path(args.result).resolve()
    if ROOT not in source.parents or not source.is_file():
        raise SystemExit("Result JSON must be an existing project-local file")
    registry = ARTIFACTS / "test-catalog" / "runs.jsonl"
    registry.parent.mkdir(parents=True, exist_ok=True)
    payload = json.loads(source.read_text())
    record = {
        "registeredAt": datetime.now(timezone.utc).isoformat(),
        "fingerprint": args.fingerprint,
        "groups": parse_groups(args.groups),
        "result": str(source.relative_to(ROOT)),
        "summary": payload,
    }
    with registry.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(record, sort_keys=True) + "\n")
    print(json.dumps(record, indent=2, sort_keys=True))
    return 0


def _value(item: object, key: str) -> str | None:
    if not isinstance(item, dict) or not isinstance(item.get(key), dict):
        return None
    raw = item[key].get("_value")
    return raw if isinstance(raw, str) else None


def _test_leaves(item: object) -> list[dict[str, object]]:
    leaves: list[dict[str, object]] = []
    if isinstance(item, dict):
        if item.get("runner") == "node:test" and item.get("selector") == "plugin:test":
            total = item.get("testCount")
            passed = item.get("passed")
            failed = item.get("failed")
            skipped = item.get("skipped")
            unexpected = item.get("unexpected")
            unrun = item.get("unrun")
            valid_counts = all(isinstance(value, int) and value >= 0 for value in (total, passed, failed, skipped))
            valid_completion = all(isinstance(value, int) and value >= 0 for value in (unexpected, unrun))
            complete = (
                valid_counts and valid_completion and total > 0
                and passed + failed + skipped == total
                and unexpected == 0 and unrun == 0
            )
            status = "Success" if complete and failed == 0 else "Failure"
            duration = item.get("durationSeconds")
            if not isinstance(duration, (int, float)):
                duration = 0.0
            leaves.append({
                "identifierURL": "node://WhisperBridge/plugin:test",
                "identifier": "plugin:test",
                "status": status if complete else "Unknown",
                "duration": float(duration),
            })
        if item.get("nodeType") == "Test Case" and isinstance(item.get("nodeIdentifierURL"), str):
            result = item.get("result")
            status = {
                "Passed": "Success",
                "Failed": "Failure",
                "Skipped": "Skipped",
                "Expected Failure": "Expected Failure",
            }.get(result, str(result or "Unknown"))
            duration = item.get("durationInSeconds")
            if not isinstance(duration, (int, float)):
                duration = 0.0
            leaves.append({
                "identifierURL": item["nodeIdentifierURL"],
                "identifier": item.get("nodeIdentifier") or item.get("name") or item["nodeIdentifierURL"],
                "status": status,
                "duration": float(duration),
            })
        if isinstance(item.get("status"), str) and isinstance(item.get("identifierURL"), str):
            leaves.append({
                "identifierURL": item["identifierURL"],
                "identifier": item.get("identifier") or item["identifierURL"],
                "status": item["status"],
                "duration": float(item.get("duration") or 0),
            })
            return leaves
        status = _value(item, "testStatus")
        identifier_url = _value(item, "identifierURL")
        if status and identifier_url:
            leaves.append({
                "identifierURL": identifier_url,
                "identifier": _value(item, "identifier") or _value(item, "name") or identifier_url,
                "status": status,
                "duration": float(_value(item, "duration") or 0),
            })
        for value in item.values():
            leaves.extend(_test_leaves(value))
    elif isinstance(item, list):
        for value in item:
            leaves.extend(_test_leaves(value))
    return leaves


def _failed_ui_runner_bundles(item: object) -> set[str]:
    bundles: set[str] = set()

    def visit(node: object, bundle: str | None = None) -> None:
        if isinstance(node, dict):
            if node.get("nodeType") == "UI test bundle":
                bundle = node.get("name") if isinstance(node.get("name"), str) else None
            if (
                bundle
                and node.get("nodeType") == "Test Case"
                and node.get("result") == "Failed"
                and not isinstance(node.get("nodeIdentifierURL"), str)
                and "Runner" in str(node.get("name", ""))
            ):
                bundles.add(bundle)
            for value in node.values():
                visit(value, bundle)
        elif isinstance(node, list):
            for value in node:
                visit(value, bundle)

    visit(item)
    return bundles


def summarize(args: argparse.Namespace) -> int:
    sources = [Path(result).resolve() for result in args.result]
    if any(ROOT not in source.parents or not source.is_file() for source in sources):
        raise SystemExit("Saved xcresult test JSON must be an existing project-local file")
    names = parse_groups(args.groups)
    requested = tuple(dict.fromkeys(selector for name in names for selector in GROUPS[name].selectors))
    selectors = tuple(
        selector for selector in requested
        if not any(selector.startswith(parent + "/") for parent in requested if parent != selector)
    )
    attempts: dict[str, list[dict[str, object]]] = {}
    for source in sources:
        report = json.loads(source.read_text())
        for leaf in _test_leaves(report):
            attempt = dict(leaf)
            attempt["result"] = str(source.relative_to(ROOT))
            attempts.setdefault(str(leaf["identifierURL"]), []).append(attempt)
        for bundle in _failed_ui_runner_bundles(report):
            for selector in selectors:
                if selector.split("/", 1)[0] != bundle:
                    continue
                identifier_url = f"node://WhisperBridge/{selector}"
                attempts.setdefault(identifier_url, []).append({
                    "identifierURL": identifier_url,
                    "identifier": f"{selector} (UI test runner bootstrap failure)",
                    "status": "Failure",
                    "duration": 0.0,
                    "result": str(source.relative_to(ROOT)),
                })
    leaves = [history[-1] for history in attempts.values()]

    def leaf_selector(leaf: dict[str, object]) -> str:
        url = str(leaf["identifierURL"])
        if url.startswith("node://WhisperBridge/"):
            return url.removeprefix("node://WhisperBridge/")
        marker = "/WhisperBridge/"
        path = url.split(marker, 1)[-1]
        parts = [part for part in path.split("/") if part and part not in {"Selected%20tests"} and not part.endswith(".xctest")]
        if len(parts) >= 3:
            return "/".join(parts[:2] + [parts[-1].removesuffix("()")])
        return "/".join(parts).removesuffix("()")

    normalized = [(leaf_selector(leaf), leaf) for leaf in leaves]
    retried_test_names = {
        leaf_selector(history[-1]) for history in attempts.values() if len(history) > 1
    }
    passed: list[str] = []
    failed: list[str] = []
    unrun: list[str] = []
    for selector in selectors:
        matches = [leaf for name, leaf in normalized if name == selector or name.startswith(selector + "/")]
        if not matches:
            unrun.append(selector)
        elif all(leaf["status"] in {"Success", "Expected Failure", "Skipped"} for leaf in matches):
            passed.append(selector)
        else:
            failed.append(selector)
    unexpected = sorted({name for name, _ in normalized if not any(name == selector or name.startswith(selector + "/") for selector in selectors)})
    retried = [
        selector for selector in selectors
        if any(name == selector or name.startswith(selector + "/") for name in retried_test_names)
    ]
    payload = {
        "groups": names,
        "expectedSelectors": list(selectors),
        "executedTests": leaves,
        "passedSelectors": passed,
        "failedSelectors": failed,
        "retriedSelectors": retried,
        "retryHistory": [
            {"identifierURL": identifier_url, "attempts": history}
            for identifier_url, history in attempts.items() if len(history) > 1
        ],
        "missing": len(unrun),
        "unexpected": len(unexpected),
        "failed": len(failed),
        "unrun": len(unrun),
        "missingSelectors": unrun,
        "unexpectedTests": unexpected,
    }
    destination = Path(args.output).resolve()
    if ROOT not in destination.parents:
        raise SystemExit("Summary output must be project-local")
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    print(json.dumps(payload, indent=2, sort_keys=True))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    profile_parser = commands.add_parser("profile")
    profile_parser.add_argument("profile_name")
    profile_parser.add_argument("--groups", nargs="+", required=True)
    profile_parser.set_defaults(handler=profile)
    register_parser = commands.add_parser("register")
    register_parser.add_argument("--groups", nargs="+", required=True)
    register_parser.add_argument("--fingerprint", required=True)
    register_parser.add_argument("--result", required=True)
    register_parser.set_defaults(handler=register)
    summarize_parser = commands.add_parser("summarize")
    summarize_parser.add_argument("--groups", nargs="+", required=True)
    summarize_parser.add_argument("--result", nargs="+", required=True)
    summarize_parser.add_argument("--output", required=True)
    summarize_parser.set_defaults(handler=summarize)
    args = parser.parse_args()
    return args.handler(args)


if __name__ == "__main__":
    raise SystemExit(main())
