#!/usr/bin/env python3
"""Decompile a binary function using PyGhidra's native CPython 3 API.

Run via the preinstalled PyGhidra interpreter wrapper:
    arena-pyghidra examples/ghidra/decompile_demo.py /path/to/binary [func_name]
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path

import pyghidra


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: decompile_demo.py <binary> [function_name]", file=sys.stderr)
        return 2

    binary = Path(sys.argv[1]).resolve()
    target_func = sys.argv[2] if len(sys.argv) >= 3 else "main"
    if not binary.is_file():
        print(f"binary not found: {binary}", file=sys.stderr)
        return 2

    install_dir = Path(os.environ.get("GHIDRA_INSTALL_DIR", "/opt/arena/libs/stacks/ghidra"))
    pyghidra.start(install_dir=install_dir)

    from ghidra.app.decompiler import DecompInterface
    from ghidra.util.task import ConsoleTaskMonitor

    with tempfile.TemporaryDirectory(prefix="pyghidra-demo-") as tmp:
        project_dir = Path(tmp) / "proj"
        project_dir.mkdir(parents=True, exist_ok=True)
        with pyghidra.open_project(project_dir, "DemoProj", create=True) as project:
            with pyghidra.program_loader().project(project).source(str(binary)).load() as loaded:
                loaded.save(pyghidra.task_monitor())

            with pyghidra.program_context(project, f"/{binary.name}") as program:
                pyghidra.analyze(program)
                fm = program.getFunctionManager()
                funcs = list(fm.getFunctions(True))
                matches = [f for f in funcs if f.getName() == target_func]

                decompiled_c = ""
                if matches:
                    ifc = DecompInterface()
                    ifc.openProgram(program)
                    try:
                        res = ifc.decompileFunction(matches[0], 30, ConsoleTaskMonitor())
                        if res and res.decompileCompleted():
                            decompiled_c = str(res.getDecompiledFunction().getC())
                    finally:
                        ifc.dispose()

                payload = {
                    "program": program.getName(),
                    "language": str(program.getLanguageID()),
                    "function_count": len(funcs),
                    "target_function": target_func,
                    "decompiled": bool(decompiled_c.strip()),
                    "preview": "\n".join(decompiled_c.strip().splitlines()[:8]),
                }
                print(json.dumps(payload, indent=2))
                return 0 if payload["decompiled"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
