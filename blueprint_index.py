"""Blueprint editor preload: write blueprint_editor/blueprint_index.js (buildings.json + every blueprints/**/*.lua).

    python blueprint_index.py

blueprint_editor.html loads that file with a <script> tag (works from file:// and the integrated browser, no picker), so the building
palette and the blueprint list are ready on open. Run it again after adding or editing a blueprint or buildings.json.
"""
import json
import os

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "blueprint_editor")


def main():
    with open(os.path.join(ROOT, "buildings.json"), encoding="utf-8") as f:
        buildings = json.load(f)
    bps = []
    base = os.path.join(ROOT, "blueprints")
    for d, _, files in os.walk(base):
        for fn in sorted(files):
            if fn.endswith(".lua"):
                p = os.path.join(d, fn)
                with open(p, encoding="utf-8") as f:
                    bps.append({"path": os.path.relpath(p, base).replace(os.sep, "/"), "lua": f.read()})
    bps.sort(key=lambda b: b["path"])
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "blueprint_index.js"), "w", encoding="utf-8") as f:
        f.write("window.BP_INDEX=" + json.dumps({"buildings": buildings, "blueprints": bps}) + ";\n")
    print(f"blueprint_editor/blueprint_index.js: {len(buildings.get('buildings', []))} buildings, {len(bps)} blueprints")


if __name__ == "__main__":
    main()
