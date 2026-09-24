#!/usr/bin/env python3
"""Load source-index records from the system-Zig AST tool."""

from __future__ import annotations

import json
import subprocess
from collections.abc import Iterable
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
WRAPPER = ROOT / "work" / "tools" / "run-zig-source-ast.sh"
SCHEMA_VERSION = 1
TOOL_NAME = "zig-source-ast"
MAX_DIAGNOSTIC_CHARS = 4096


class SourceAstError(RuntimeError):
    """Report a failed or invalid source-index invocation."""


def load_files(paths: Iterable[str | Path]) -> dict[str, dict[str, Any]]:
    """Load and validate one source-index record per input path."""
    path_list = [str(Path(path)) for path in paths]
    if not path_list:
        raise SourceAstError("no source files were requested")
    if len(path_list) != len(set(path_list)):
        raise SourceAstError("duplicate source file paths were requested")

    completed = subprocess.run(
        [str(WRAPPER), *path_list],
        cwd=ROOT,
        capture_output=True,
        text=True,
        errors="replace",
        check=False,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()
        if len(detail) > MAX_DIAGNOSTIC_CHARS:
            detail = detail[-MAX_DIAGNOSTIC_CHARS:]
        raise SourceAstError(
            f"source AST tool failed with status {completed.returncode}: {detail}"
        )

    try:
        payload = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        raise SourceAstError(f"source AST tool returned invalid JSON: {error}") from error

    if not isinstance(payload, dict):
        raise SourceAstError("source AST output is not a JSON object")
    if payload.get("schema") != SCHEMA_VERSION:
        raise SourceAstError(
            f"unsupported source AST schema: {payload.get('schema')!r}"
        )

    tool = payload.get("tool")
    if not isinstance(tool, dict) or tool.get("name") != TOOL_NAME:
        raise SourceAstError("source AST output has an unexpected tool identity")

    file_records = payload.get("files")
    if not isinstance(file_records, list):
        raise SourceAstError("source AST output has no files array")

    records: dict[str, dict[str, Any]] = {}
    for record in file_records:
        if not isinstance(record, dict) or not isinstance(record.get("path"), str):
            raise SourceAstError("source AST output contains an invalid file record")
        path = record["path"]
        if path in records:
            raise SourceAstError(f"source AST output repeats {path}")
        if record.get("parse_errors") != 0:
            raise SourceAstError(f"source AST reported parse errors for {path}")
        for field in ("functions", "switches"):
            if not isinstance(record.get(field), list):
                raise SourceAstError(f"source AST output has no {field} array for {path}")
        records[path] = record

    expected_paths = set(path_list)
    actual_paths = set(records)
    if actual_paths != expected_paths:
        missing = sorted(expected_paths - actual_paths)
        extra = sorted(actual_paths - expected_paths)
        raise SourceAstError(
            f"source AST file set mismatch; missing={missing}, extra={extra}"
        )

    return records


def load_file(path: str | Path) -> dict[str, Any]:
    """Load one source-index record."""
    return load_files([path])[str(Path(path))]
