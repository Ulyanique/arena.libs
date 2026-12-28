"""Minimal Python smoke test: stdlib, venv-friendly, no third-party imports."""
import json
import platform
import sys
from pathlib import Path


def main() -> int:
    payload = {
        "python": sys.version.split()[0],
        "executable": str(Path(sys.executable).name),
        "platform": platform.machine(),
        "json_roundtrip": json.loads(json.dumps({"ok": True}))["ok"],
    }
    print(json.dumps(payload, indent=None))
    return 0 if payload["json_roundtrip"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
