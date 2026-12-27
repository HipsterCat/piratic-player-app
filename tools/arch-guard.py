#!/usr/bin/env python3
"""Checks the module layers of Packages/Piratic (pure Python, runs on Linux in CI).

Every target of the package sits in a layer, lowest first:

  0 Core      PiraticLogging, PiraticKit, PiraticMedia, CoreModels, Core…
  1 Catalog   PiraticMetadata, Catalog…
  2 Provider  KinoPubBackend, Provider…, Tracker…, Integrations (plugins: never depend on each other)
  3 Service   Service…
  4 CoreUI    CoreUI, UI… (shared components: buttons, viewers, cells); Core only below
  5 Feature   Feature…Core (logic) and Feature… (views); no Feature → another Feature
  6 UI        PiraticUI (legacy: design system + feature views until steps 8–9)
  7 Cards     KinoPubCards, …Cards (one source's payload as the UI's cards)
  8 AppShell  AppShell
  TestSupport and test targets may depend on anything.

Rules:
  * a target depends only on layers below its own; CoreUI… only on Core (a shared
    component knows no catalogue, provider or service: data comes in as plain values) (Core and Service may also use
    their own layer; Feature… may use its own Feature…Core);
  * no cycles;
  * a module a target's sources `import` must be one it declares (directly or
    through its declared dependencies), so a layer can't be skipped by an import alone.

A known legacy edge lives in ALLOWED with the step of the plan that removes it.
Exit code 1 and `::error::` lines (under GitHub Actions) on any violation.
"""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PACKAGE = ROOT / "Packages" / "Piratic"

# Edges that break the layers today. Each one names the step that removes it.
ALLOWED: dict[tuple[str, str], str] = {}

LAYER_NAMES = ["Core", "Catalog", "Provider", "Service", "CoreUI", "Feature", "UI", "Cards", "AppShell"]


def layer_of(name: str) -> int | None:
    if name in ("PiraticLogging", "PiraticKit", "PiraticMedia", "CoreModels") or (
            name.startswith("Core") and not name.startswith("CoreUI")):
        return 0
    if name == "PiraticMetadata" or name.startswith("Catalog"):
        return 1
    if name == "KinoPubBackend" or name.startswith(("Provider", "Tracker", "Integration")):
        return 2
    if name.startswith("Service"):
        return 3
    if name.startswith("CoreUI") or (name.startswith("UI") and name[2:3].isupper()):
        return 4
    if name.startswith("Feature"):
        return 5
    if name == "PiraticUI":
        return 6
    if name.endswith("Cards"):
        return 7
    if name == "AppShell":
        return 8
    return None


def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


def parse_targets(manifest: str) -> dict[str, dict]:
    """name -> {"test": bool, "deps": [internal names], "path": str | None}"""
    # What follows only re-reads the same targets for `tools/linux-tests.sh`.
    text = strip_comments(manifest).split("#if os(Linux)")[0]
    targets: dict[str, dict] = {}
    for match in re.finditer(r"\.(target|testTarget|executableTarget)\s*\(", text):
        # The call's argument list: up to the matching parenthesis.
        depth, i = 1, match.end()
        while depth and i < len(text):
            depth += {"(": 1, ")": -1}.get(text[i], 0)
            i += 1
        body = text[match.end():i - 1]
        name = re.search(r'name:\s*"([^"]+)"', body).group(1)
        deps: list[str] = []
        dep_match = re.search(r"dependencies:\s*\[", body)
        if dep_match:
            depth, j = 1, dep_match.end()
            while depth and j < len(body):
                depth += {"[": 1, "]": -1}.get(body[j], 0)
                j += 1
            dep_text = body[dep_match.end():j - 1]
            dep_text = re.sub(r"\.product\s*\([^)]*\)", "", dep_text)  # external products
            deps += re.findall(r'"([^"]+)"', dep_text)
            deps += re.findall(r'\.target\s*\(\s*name:\s*"([^"]+)"', dep_text)
        path = re.search(r'path:\s*"([^"]+)"', body)
        targets[name] = {
            "test": match.group(1) == "testTarget",
            "deps": sorted(set(deps)),
            "path": path.group(1) if path else None,
        }
    return targets


def source_dir(name: str, info: dict) -> Path:
    if info["path"]:
        return PACKAGE / info["path"]
    return PACKAGE / ("Tests" if info["test"] else "Sources") / name


IMPORT = re.compile(r"^\s*(?:@[\w()]+\s+)*(?:public\s+|internal\s+|package\s+|private\s+|fileprivate\s+)?"
                    r"import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?(\w+)", re.M)


def imports_of(directory: Path) -> dict[str, list[str]]:
    found: dict[str, list[str]] = {}
    for path in sorted(directory.rglob("*.swift")):
        for module in IMPORT.findall(strip_comments(path.read_text(encoding="utf-8", errors="replace"))):
            found.setdefault(module, []).append(str(path.relative_to(ROOT)))
    return found


def main() -> int:
    manifest = PACKAGE / "Package.swift"
    targets = parse_targets(manifest.read_text(encoding="utf-8"))
    errors: list[str] = []

    for name, info in targets.items():
        if info["test"] or name == "TestSupport":
            continue
        if layer_of(name) is None:
            errors.append(f"{name}: no layer — name it Core…/Catalog…/Provider…/Tracker…/Service…/Feature…, "
                          f"or add it to layer_of() in tools/arch-guard.py")

    # Layer rules on declared edges.
    for name, info in targets.items():
        if info["test"] or name == "TestSupport":
            continue
        mine = layer_of(name)
        if mine is None:
            continue
        for dep in info["deps"]:
            if dep not in targets:
                continue
            if (name, dep) in ALLOWED:
                continue
            theirs = layer_of(dep)
            if dep == "TestSupport" or theirs is None:
                errors.append(f"{name} → {dep}: production code can't depend on {dep}")
                continue
            own_core = name.startswith("Feature") and dep == f"{name}Core"
            same_ok = LAYER_NAMES[mine] in ("Core", "Service")
            if LAYER_NAMES[mine] == "CoreUI" and theirs != 0 and not (theirs == mine and dep.startswith("CoreUI")):
                errors.append(f"{name} (CoreUI) → {dep} ({LAYER_NAMES[theirs]}): "
                              f"a shared component depends on Core only")
                continue
            if theirs > mine or (theirs == mine and not (same_ok or own_core)):
                errors.append(f"{name} ({LAYER_NAMES[mine]}) → {dep} ({LAYER_NAMES[theirs]}): "
                              f"a target depends only on layers below its own")

    # Cycles.
    state: dict[str, int] = {}

    def visit(node: str, trail: list[str]) -> None:
        state[node] = 1
        for dep in targets.get(node, {}).get("deps", []):
            if dep not in targets:
                continue
            if state.get(dep) == 1:
                errors.append("cycle: " + " → ".join(trail[trail.index(dep):] + [dep]))
            elif dep not in state:
                visit(dep, trail + [dep])
        state[node] = 2

    for name in targets:
        if name not in state:
            visit(name, [name])

    # Imports must be declared (transitively).
    def closure(name: str) -> set[str]:
        seen: set[str] = set()
        stack = list(targets[name]["deps"])
        while stack:
            dep = stack.pop()
            if dep in seen or dep not in targets:
                continue
            seen.add(dep)
            stack += targets[dep]["deps"]
        return seen

    for name, info in targets.items():
        directory = source_dir(name, info)
        if not directory.is_dir():
            errors.append(f"{name}: no sources at {directory.relative_to(ROOT)}")
            continue
        reachable = closure(name)
        for module, files in imports_of(directory).items():
            if module in targets and module != name and module not in reachable:
                errors.append(f"{name} imports {module} without depending on it ({files[0]})")

    in_actions = os.environ.get("GITHUB_ACTIONS") == "true"
    for error in errors:
        print(f"::error::arch-guard: {error}" if in_actions else f"arch-guard: {error}")
    allowed_used = [f"{a} → {b} ({why})" for (a, b), why in ALLOWED.items()
                    if a in targets and b in targets[a]["deps"]]
    print(f"arch-guard: {len(targets)} targets, {len(errors)} problem(s); "
          f"{len(allowed_used)} legacy edge(s) allowed: " + "; ".join(allowed_used))
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
