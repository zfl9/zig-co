"""Shared fixture mechanics for the gate-teeth sweep."""

from __future__ import annotations

import pathlib
import shutil
from typing import Callable

from repo import newest_run_dir

from runner import Command, Skip


class Fixtures:
    def __init__(self, scratch: pathlib.Path, repo: pathlib.Path, tools: pathlib.Path) -> None:
        self.scratch = scratch
        self.repo = repo
        self.tools = tools
        self._case = ""
        self.created: list[pathlib.Path] = []

    def begin(self, name: str) -> pathlib.Path:
        self._case = name
        directory = self.dir()
        directory.mkdir(parents=True, exist_ok=True)
        self.created.append(directory)
        return directory

    def dir(self) -> pathlib.Path:
        if not self._case:
            raise RuntimeError("no sweep case is active")
        return self.scratch / self._case

    def path(self, relative: str | pathlib.Path) -> pathlib.Path:
        return self.dir() / relative

    def write(self, relative: str | pathlib.Path, text: str) -> pathlib.Path:
        path = self.path(relative)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def append(self, relative: str | pathlib.Path, text: str) -> pathlib.Path:
        path = self.path(relative)
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a") as stream:
            stream.write(text)
        return path

    def copy(self, source: pathlib.Path, relative: str | pathlib.Path | None = None) -> pathlib.Path:
        target = self.path(relative or pathlib.Path(source).name)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        return target

    def copy_repo(self, relative: str | pathlib.Path) -> pathlib.Path:
        return self.copy(self.repo / relative, pathlib.Path(relative).name)

    def clone_pass(self) -> pathlib.Path:
        """Copy the lowering facade and its internal directory into the case fixture."""
        root = self.dir()
        shutil.copy2(self.repo / "src/z_lowering.zig", root / "z_lowering.zig")
        internal = self.repo / "src/z_lowering"
        if internal.is_dir():
            shutil.copytree(internal, root / "z_lowering", dirs_exist_ok=True)
        return root

    def replace_once(self, path: pathlib.Path, old: str, new: str) -> pathlib.Path:
        text = path.read_text()
        if text.count(old) != 1:
            raise RuntimeError(f"{path}: expected one occurrence of the mutation anchor")
        path.write_text(text.replace(old, new, 1))
        return path

    def remove_lines(self, path: pathlib.Path, predicate: Callable[[str], bool]) -> pathlib.Path:
        lines = path.read_text(errors="replace").splitlines(True)
        kept = [line for line in lines if not predicate(line)]
        if len(kept) == len(lines):
            raise RuntimeError(f"{path}: no line matched the mutation")
        path.write_text("".join(kept))
        return path

    def write_script(self, relative: str | pathlib.Path, body: str) -> pathlib.Path:
        path = self.write(relative, body)
        path.chmod(0o755)
        return path

    def command(self, *argv: str | pathlib.Path, env: dict[str, str] | None = None) -> Command:
        return Command(tuple(argv), env=env or {}, cwd=self.repo)

    def gate(self, tool: str, *args: str | pathlib.Path, env: dict[str, str] | None = None) -> Command:
        path = self.tools / tool
        if not path.exists():
            path = self.tools.parent / tool
        if path.suffix == ".py":
            return self.command("python3", path, *args, env=env)
        if path.suffix == ".sh":
            return self.command("bash", path, *args, env=env)
        return self.command(path, *args, env=env)

    def live_reject_log(self, corpus: str) -> pathlib.Path:
        """Find a reject log whose case file still exists, or skip the tooth."""
        if corpus == "tests-reject":
            log_root = self.repo / "work/log/run-reject"
            case_root = self.repo / "tests-reject"
        elif corpus == "tests-probe/iterator-reject":
            log_root = self.repo / "work/log/run-iterator-reject"
            case_root = self.repo / "tests-probe/iterator-reject"
        else:
            raise ValueError(f"unknown reject corpus: {corpus}")
        for log in sorted(log_root.glob("t_*.c.log")):
            case = log.name[len("t_"):-len(".c.log")]
            if (case_root / f"{case}.zig").is_file():
                return log
        raise Skip(f"no {log_root.relative_to(self.repo)} log with a live case")

    def newest_run(self, gate: str) -> pathlib.Path:
        try:
            return newest_run_dir(f"gate-{gate}/run-tests-*")
        except RuntimeError:
            raise Skip(f"no work/log/gate-{gate} run") from None
