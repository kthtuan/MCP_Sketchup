"""Build the SketchUp extension and its local MCP distribution."""

import re
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parent
LOADER = ROOT / "ai_sketch_bridge.rb"


def main() -> None:
    match = re.search(r"extension\.version\s*=\s*['\"]([0-9]+\.[0-9]+\.[0-9]+)['\"]",
                      LOADER.read_text(encoding="utf-8"))
    if not match:
        raise ValueError("Set extension.version to a major.minor.patch version in the loader.")

    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    stem = f"AI_Sketch_Bridge_{match.group(1)}"
    rbz = dist / f"{stem}.rbz"
    bundle = dist / f"{stem}.zip"

    with ZipFile(rbz, "w", ZIP_DEFLATED) as package:
        for source in [LOADER, *sorted((ROOT / "ai_sketch_bridge").rglob("*.rb"))]:
            package.write(source, source.relative_to(ROOT))

    with ZipFile(bundle, "w", ZIP_DEFLATED) as package:
        package.write(rbz, rbz.name)
        package.write(ROOT / "sketchup_mcp_bridge.py", "sketchup_mcp_bridge.py")
        package.write(ROOT / "README.md", "HUONG_DAN.md")
        for filename in ("Bridge.cs", "Setup.cs", "Cai-MCP.cmd"):
            source = ROOT / "windows" / filename
            if source.suffix == ".cmd":
                content = source.read_text(encoding="utf-8").replace("\n", "\r\n")
                package.writestr(filename, content.encode("utf-8"))
            else:
                package.write(source, filename)
        package.write(ROOT / "examples" / "Mat_da_R35.json", "Mat_da_R35.json")

    print(rbz)
    print(bundle)


if __name__ == "__main__":
    main()
