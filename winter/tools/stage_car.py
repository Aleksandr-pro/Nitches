#!/usr/bin/env python3
"""Stage the driveable car model into the WRS-2 project.

The shared car GLBs live in src/assets/models/cars/ and are tracked by Git LFS.
The WRS-2 CI job checks out without LFS (that keeps the Nitches model pull
optional), so this script is the single place that decides where the car comes
from:

  1. src/assets/models/cars/audi_r8_v10_plus.glb  (LFS, the canonical source)
  2. winter/assets/cars/car_source.glb            (plain copy, if committed raw)
  3. winter/assets/cars/car_source.glb.b64        (base64 copy)

The base64 copy exists because .gitattributes sends every *.glb through Git LFS.
The WRS-2 CI job checks out without LFS so that the (large) Nitches model pull
stays optional, which means a committed .glb would arrive as a 130-byte pointer.
Base64 is just text, so it survives the checkout intact and the car is always
a real, driveable model.

Either way the result lands at winter/assets/cars/car.glb and must be a real
GLB - an LFS pointer file is 130 bytes of text starting with "version https://",
and shipping that would give the player an invisible car.
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
TARGET = ROOT / "winter" / "assets" / "cars" / "car.glb"
SOURCES = [
    ROOT / "src" / "assets" / "models" / "cars" / "audi_r8_v10_plus.glb",
    ROOT / "winter" / "assets" / "cars" / "car_source.glb",
]
BASE64_SOURCES = [
    ROOT / "winter" / "assets" / "cars" / "car_source.glb.b64",
]


def is_real_glb(path: Path) -> bool:
    if not path.exists() or path.stat().st_size < 4096:
        return False
    with path.open("rb") as handle:
        head = handle.read(4)
    return head == b"glTF"


def glb_summary(path: Path) -> str:
    data = path.read_bytes()
    json_length = struct.unpack("<I", data[12:16])[0]
    import json

    doc = json.loads(data[20 : 20 + json_length])
    tris = 0
    for mesh in doc.get("meshes", []):
        for primitive in mesh["primitives"]:
            if "indices" in primitive:
                tris += doc["accessors"][primitive["indices"]]["count"] // 3
            else:
                tris += doc["accessors"][primitive["attributes"]["POSITION"]]["count"] // 3
    wheels = sum(1 for node in doc.get("nodes", []) if str(node.get("name", "")).endswith("_Spin"))
    return (f"{path.stat().st_size / 1e6:.2f} MB, {tris} triangles, "
            f"{len(doc.get('materials', []))} materials, {wheels} wheels")


def main() -> int:
    for source in SOURCES:
        if is_real_glb(source):
            TARGET.parent.mkdir(parents=True, exist_ok=True)
            if source.resolve() != TARGET.resolve():
                TARGET.write_bytes(source.read_bytes())
            print(f"Staged car from {source.relative_to(ROOT)}: {glb_summary(TARGET)}")
            return 0
        print(f"  skipped {source.relative_to(ROOT)} (missing or LFS pointer)")

    # Base64 fallback: decode into the target, then validate as a GLB below.
    import base64

    for encoded in BASE64_SOURCES:
        if not encoded.exists():
            continue
        TARGET.parent.mkdir(parents=True, exist_ok=True)
        raw = base64.b64decode(encoded.read_text(encoding="ascii"))
        TARGET.write_bytes(raw)
        if is_real_glb(TARGET):
            print(f"Staged car from {encoded.relative_to(ROOT)}: {glb_summary(TARGET)}")
            return 0
        print(f"  decoded {encoded.relative_to(ROOT)} but it is not a GLB")
        TARGET.unlink(missing_ok=True)

    print("ERROR: no real car GLB available for WRS-2", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
