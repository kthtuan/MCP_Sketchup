"""Build the SketchUp extension and its local MCP distribution."""

import json
import re
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parent
LOADER = ROOT / "ai_sketch_bridge.rb"
MAIN_RB = ROOT / "ai_sketch_bridge" / "main.rb"
PACKAGE_JSON = ROOT / "package.json"


def main() -> None:
    match = re.search(r"extension\.version\s*=\s*['\"]([0-9]+\.[0-9]+\.[0-9]+)['\"]",
                      LOADER.read_text(encoding="utf-8"))
    if not match:
        raise ValueError("Set extension.version to a major.minor.patch version in the loader.")
    version = match.group(1)
    main_match = re.search(r"def\s+self\.extension_version\s*\r?\n\s*['\"]([0-9]+\.[0-9]+\.[0-9]+)['\"]",
                           MAIN_RB.read_text(encoding="utf-8"))
    if not main_match or main_match.group(1) != version:
        raise ValueError(
            f"Version mismatch: ai_sketch_bridge.rb has {version}, "
            f"but ai_sketch_bridge/main.rb has {main_match.group(1) if main_match else 'none'}."
        )
    if PACKAGE_JSON.is_file():
        pkg_ver = json.loads(PACKAGE_JSON.read_text(encoding="utf-8")).get("version")
        if pkg_ver != version:
            raise ValueError(
                f"Version mismatch: ai_sketch_bridge.rb has {version}, "
                f"but package.json has {pkg_ver}."
            )

    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    stem = f"AI_Sketch_Bridge_{version}"
    rbz = dist / f"{stem}.rbz"
    bundle = dist / f"{stem}.zip"

    ui_dir = ROOT / "ai_sketch_bridge" / "ui"
    ui_files = sorted(p for p in ui_dir.rglob("*") if p.is_file()) if ui_dir.is_dir() else []

    with ZipFile(rbz, "w", ZIP_DEFLATED) as package:
        for source in [LOADER, *sorted((ROOT / "ai_sketch_bridge").rglob("*.rb")), *ui_files]:
            package.write(source, source.relative_to(ROOT))
        for node_file in sorted((ROOT / "node").rglob("*.mjs")):
            package.write(node_file, Path("ai_sketch_bridge") / node_file.relative_to(ROOT))

    with ZipFile(bundle, "w", ZIP_DEFLATED) as package:
        package.write(rbz, rbz.name)
        package.write(ROOT / "sketchup_mcp_bridge.py", "sketchup_mcp_bridge.py")
        package.write(ROOT / "README.md", "HUONG_DAN.md")
        package.write(ROOT / "README.en.md", "GUIDE_EN.md")
        cai_cmd = ROOT / "windows" / "Cai-MCP.cmd"
        package.writestr("Cai-MCP.cmd", cai_cmd.read_text(encoding="utf-8").replace("\n", "\r\n").encode("utf-8"))
        package.write(ROOT / "examples" / "Mat_da_R35.json", "Mat_da_R35.json")
        if PACKAGE_JSON.is_file():
            package.write(PACKAGE_JSON, "package.json")
        for node_file in sorted((ROOT / "node").rglob("*.mjs")):
            package.write(node_file, node_file.relative_to(ROOT))

    print(rbz)
    print(bundle)


if __name__ == "__main__":
    main()
