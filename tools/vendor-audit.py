#!/usr/bin/env python3
"""Offline dependency auditor for the vendored Debian package set.

Why this exists
---------------
arena.libs ships .deb files so that a sandboxed VM without access to
deb.debian.org can still install build tooling. `dpkg -i *.deb` silently
leaves packages unpacked-but-unconfigured when a dependency of a dependency
is missing, which then shows up much later as a weird linker or missing
header error. This tool answers, before you install anything:

  * which vendored packages can be installed right now, given the VM's
    already-installed packages,
  * which dependencies are missing from BOTH the VM and the vendor set,
  * in which order to install the vendored packages,
  * which vendored files are duplicates/conflicting versions.

Usage
-----
    python3 tools/vendor-audit.py                 # human report
    python3 tools/vendor-audit.py --json          # machine readable
    python3 tools/vendor-audit.py --order         # print install order only
    python3 tools/vendor-audit.py --require-all   # exit 1 if anything is missing

Exit codes: 0 = fine (or missing deps tolerated), 1 = --require-all and
something is missing, 2 = usage/environment error.
"""

from __future__ import annotations

import argparse
import functools
import json
import os
import re
import shutil
import subprocess
import sys
import glob

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VENDOR_DEB_GLOB = os.path.join(REPO_ROOT, "vendor", "deb", "*", "*", "*.deb")

# Dependencies we never try to resolve: they are provided by the base image
# itself (dpkg/apt machinery) or are not needed at build time.
IGNORED_REQUIREMENTS = {
    "debconf",
    "debconf-2.0",
    "dpkg",
    "install-info",
    "multiarch-support",
}


# --------------------------------------------------------------------------
# dpkg helpers
# --------------------------------------------------------------------------
def have_dpkg() -> bool:
    return shutil.which("dpkg") is not None and shutil.which("dpkg-deb") is not None


def dpkg_deb_field(path: str, field: str) -> str:
    try:
        out = subprocess.run(
            ["dpkg-deb", "-f", path, field],
            capture_output=True, text=True, check=True,
        )
        return out.stdout.strip()
    except subprocess.CalledProcessError:
        return ""


@functools.lru_cache(maxsize=None)
def installed_index() -> dict[str, list[tuple[str, str]]]:
    """name -> [(version, provided_by_or_name), ...] for installed packages."""
    index: dict[str, list[tuple[str, str]]] = {}
    out = subprocess.run(
        ["dpkg-query", "-W", "-f", "${Package}\t${Version}\t${Status}\t${Provides}\n"],
        capture_output=True, text=True, check=True,
    ).stdout
    for line in out.splitlines():
        parts = line.split("\t")
        if len(parts) < 3:
            continue
        name, version, status = parts[0], parts[1], parts[2]
        provides = parts[3] if len(parts) > 3 else ""
        if "installed" not in status:
            continue
        index.setdefault(name, []).append((version, name))
        for prov in provides.split(","):
            prov = prov.strip()
            if not prov:
                continue
            m = re.match(r"^([^\s(=]+)\s*(?:\(\s*=\s*([^)]+?)\s*\))?$", prov)
            if not m:
                continue
            pname, pver = m.group(1), (m.group(2) or version)
            index.setdefault(pname, []).append((pver, name))
    return index


def version_ok(have: str, op: str, want: str) -> bool:
    if not op:
        return True
    if not have:
        return False
    res = subprocess.run(
        ["dpkg", "--compare-versions", have, op, want],
        capture_output=True, text=True,
    )
    return res.returncode == 0


# --------------------------------------------------------------------------
# dependency parsing
# --------------------------------------------------------------------------
ALT_RE = re.compile(r"^(?P<name>[^\s(:]+)(?::\w+)?\s*(?:\(\s*(?P<op>>>|<<|>=|<=|=|>|<)\s*(?P<ver>[^)]+?)\s*\))?\s*(?:\[[^\]]*\])?\s*(?:<[^>]*>)?")


def parse_dep_groups(field: str) -> list[list[tuple[str, str, str]]]:
    """'a (>= 1) | b, c' -> [[('a','>=','1'),('b','','')],[('c','','')]]"""
    groups: list[list[tuple[str, str, str]]] = []
    for group in field.split(","):
        group = group.strip()
        if not group:
            continue
        alts = []
        for alt in group.split("|"):
            m = ALT_RE.match(alt.strip())
            if not m:
                continue
            name = m.group("name").strip()
            op = (m.group("op") or "").strip()
            ver = (m.group("ver") or "").strip()
            if name in IGNORED_REQUIREMENTS:
                continue
            alts.append((name, op, ver))
        if alts:
            groups.append(alts)
    return groups


class Package:
    def __init__(self, path: str):
        self.path = path
        self.file = os.path.basename(path)
        self.name = dpkg_deb_field(path, "Package")
        self.version = dpkg_deb_field(path, "Version")
        self.arch = dpkg_deb_field(path, "Architecture")
        self.depends = parse_dep_groups(dpkg_deb_field(path, "Pre-Depends") + "," + dpkg_deb_field(path, "Depends"))
        self.provides: list[tuple[str, str]] = []
        for prov in dpkg_deb_field(path, "Provides").split(","):
            prov = prov.strip()
            if not prov:
                continue
            m = re.match(r"^([^\s(=]+)\s*(?:\(\s*=\s*([^)]+?)\s*\))?$", prov)
            if m:
                self.provides.append((m.group(1), (m.group(2) or self.version)))

    def __repr__(self) -> str:
        return f"{self.name}={self.version}"


def load_vendor() -> list[Package]:
    paths = sorted(glob.glob(VENDOR_DEB_GLOB))
    if not paths:
        paths = sorted(glob.glob(os.path.join(REPO_ROOT, "*.deb")))
    return [Package(p) for p in paths]


# --------------------------------------------------------------------------
# resolution
# --------------------------------------------------------------------------
def select_versions(packages: list[Package]) -> tuple[dict[str, Package], list[Package]]:
    """Pick one version per package name (the highest), like apt would."""
    chosen: dict[str, Package] = {}
    superseded: list[Package] = []
    for pkg in packages:
        cur = chosen.get(pkg.name)
        if cur is None:
            chosen[pkg.name] = pkg
        elif version_ok(pkg.version, ">>", cur.version):
            superseded.append(cur)
            chosen[pkg.name] = pkg
        else:
            superseded.append(pkg)
    return chosen, superseded


def audit(packages: list[Package]) -> dict:
    installed = installed_index()
    chosen, superseded = select_versions(packages)

    provided_by_vendor: dict[str, tuple[Package, str]] = {
        name: (pkg, pkg.version) for name, pkg in chosen.items()
    }
    for pkg in chosen.values():
        for prov, pver in pkg.provides:
            provided_by_vendor.setdefault(prov, (pkg, pver))

    def classify(name: str, op: str, ver: str) -> tuple[str, str | None]:
        """ok (installed) | vendor (vendor set provides it) | drift | missing."""
        have = installed.get(name, [])
        if any(version_ok(v, op, ver) for v, _ in have):
            return "ok", None
        vp = provided_by_vendor.get(name)
        if vp is not None and version_ok(vp[1], op, ver):
            return "vendor", None
        if have:
            return "drift", ", ".join(sorted({v for v, _ in have if v}))
        return "missing", None

    def evaluate(alts) -> tuple[str, dict | None]:
        """Satisfied by installed+vendor set?"""
        failures = []
        for name, op, ver in alts:
            kind, info = classify(name, op, ver)
            if kind in ("ok", "vendor"):
                return "ok", None
            failures.append({"name": name, "op": op, "version": ver,
                             "installed": info, "kind": kind})
        kind = "missing" if any(f["kind"] == "missing" for f in failures) else "drift"
        desc = " | ".join(
            f"{f['name']}" + (f" ({f['op']} {f['version']})" if f["op"] else "")
            for f in failures
        )
        return kind, {"requirement": desc, "failures": failures}

    installable: list[Package] = []
    pending: list[Package] = []
    problems: list[dict] = []

    for pkg in chosen.values():
        bad = []
        for alts in pkg.depends:
            kind, detail = evaluate(alts)
            if kind != "ok":
                bad.append((kind, detail))
        if bad:
            pending.append(pkg)
            for kind, detail in bad:
                problems.append({
                    "package": pkg.name,
                    "version": pkg.version,
                    "kind": kind,
                    "requirement": detail["requirement"],
                    "installed": "; ".join(
                        f"{f['name']}={f['installed']}" for f in detail["failures"] if f["installed"]
                    ),
                    "missing": [f["name"] for f in detail["failures"] if f["kind"] == "missing"],
                })
        else:
            installable.append(pkg)

    # A package is only truly blocked when one of its dependencies is neither
    # installed nor going to be provided by the vendor set. Everything else is
    # "chained": resolvable by installing in the right order.
    changed = True
    while changed:
        changed = False
        for pkg in list(pending):
            blocked_really = False
            for alts in pkg.depends:
                ok = False
                for name, op, ver in alts:
                    if any(version_ok(v, op, ver) for v, _ in installed.get(name, [])):
                        ok = True
                        break
                    cand = provided_by_vendor.get(name)
                    if cand is not None and version_ok(cand[1], op, ver):
                        ok = True
                        break
                if not ok:
                    blocked_really = True
                    break
            if not blocked_really:
                pending.remove(pkg)
                installable.append(pkg)
                changed = True

    # Topological install order over the installable set.
    order: list[str] = []
    by_name: dict[str, Package] = {p.name: p for p in installable}
    for p in installable:
        for prov, _ in p.provides:
            by_name.setdefault(prov, p)
    seen: set[str] = set()
    visiting: set[str] = set()

    def visit(pkg: Package) -> None:
        if pkg.name in seen or pkg.name in visiting:
            return
        visiting.add(pkg.name)
        for alts in pkg.depends:
            for name, _op, _ver in alts:
                dep = by_name.get(name)
                if dep is not None:
                    visit(dep)
                    break
        visiting.discard(pkg.name)
        seen.add(pkg.name)
        order.append(pkg.file)

    for pkg in sorted(installable, key=lambda p: p.name):
        visit(pkg)

    missing_names: list[str] = []
    drift: dict[str, dict] = {}
    for prob in problems:
        for name in prob["missing"]:
            if name not in missing_names:
                missing_names.append(name)
        if prob["kind"] == "drift":
            for f in re.finditer(r"(\S+?)=(\S+)", prob["installed"]):
                drift.setdefault(f.group(1), {
                    "installed": f.group(2),
                    "required_by": [],
                })["required_by"].append(prob["package"])

    return {
        "vendor_total": len(packages),
        "selected": len(chosen),
        "installable": sorted(p.name for p in installable),
        "blocked": [
            {"package": p.name, "version": p.version, "file": p.file,
             "needs": sorted({d["requirement"] for d in problems if d["package"] == p.name})}
            for p in pending
        ],
        "problems": problems,
        "missing_names": sorted(missing_names),
        "version_drift": drift,
        "superseded": [f"{p.name}={p.version}" for p in superseded],
        "install_order": order,
        "duplicate_files": detect_duplicate_files(packages),
    }


def detect_duplicate_files(packages: list[Package]) -> list[dict]:
    """Byte-identical .deb files (e.g. 'foo.deb' and 'foo (1).deb')."""
    import hashlib

    by_hash: dict[str, list[str]] = {}
    for pkg in packages:
        h = hashlib.sha256()
        with open(pkg.path, "rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 20), b""):
                h.update(chunk)
        by_hash.setdefault(h.hexdigest(), []).append(pkg.file)
    return [
        {"sha256": h, "files": files}
        for h, files in by_hash.items()
        if len(files) > 1
    ]


# --------------------------------------------------------------------------
# reporting
# --------------------------------------------------------------------------
def human_report(result: dict) -> str:
    out = []
    out.append(f"vendored .deb files : {result['vendor_total']}")
    out.append(f"distinct packages   : {result['selected']}")
    out.append(f"installable now     : {len(result['installable'])}")
    out.append(f"not installable     : {len(result['blocked'])}")

    if result["superseded"]:
        out.append("")
        out.append("Superseded duplicate versions (only the newest is used):")
        for item in result["superseded"]:
            out.append(f"  - {item}")

    if result["duplicate_files"]:
        out.append("")
        out.append("Byte-identical files (safe to delete the extras):")
        for group in result["duplicate_files"]:
            out.append("  - " + "  ==  ".join(group["files"]))

    if result["missing_names"]:
        out.append("")
        out.append("MISSING PACKAGES - neither installed in this VM nor vendored:")
        for name in result["missing_names"]:
            users = sorted({p["package"] for p in result["problems"]
                            if name in p["missing"] or f"{name} " in p["requirement"] + " "})
            out.append(f"  - {name:<24} required by: {', '.join(users)}")
        out.append("")
        out.append("Re-fetch them on a machine with Debian mirror access:")
        out.append("  " + " ".join(result["missing_names"]))

    if result["version_drift"]:
        out.append("")
        out.append("VERSION DRIFT - installed version does not satisfy the vendor pin:")
        for name, info in sorted(result["version_drift"].items()):
            out.append(f"  - {name}: installed {info['installed']}, "
                       f"pinned by {', '.join(sorted(set(info['required_by'])))}")

    if result["blocked"]:
        out.append("")
        out.append("Packages that cannot be installed in this VM as-is:")
        for item in result["blocked"]:
            out.append(f"  - {item['package']} ({item['version']})")
            for need in item["needs"]:
                out.append(f"      needs {need}")

    out.append("")
    out.append("Install order (dependencies first):")
    out.append("  " + " ".join(result["install_order"]))
    return "\n".join(out)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--json", action="store_true", help="emit JSON")
    ap.add_argument("--order", action="store_true", help="print install order only")
    ap.add_argument("--require-all", action="store_true", help="exit 1 if any dependency is missing")
    args = ap.parse_args()

    if not have_dpkg():
        print("error: dpkg/dpkg-deb not found (this tool only makes sense on Debian/Ubuntu)", file=sys.stderr)
        return 2

    packages = load_vendor()
    if not packages:
        print(f"error: no .deb files found (looked in {VENDOR_DEB_GLOB})", file=sys.stderr)
        return 2

    result = audit(packages)

    if args.order:
        for name in result["install_order"]:
            print(name)
        return 0
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(human_report(result))

    if args.require_all and (result["missing_names"] or result["blocked"]):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
