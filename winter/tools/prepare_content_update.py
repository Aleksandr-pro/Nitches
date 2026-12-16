#!/usr/bin/env python3
"""Build the data-only updater manifest; never package scripts or executable code."""
import hashlib
import json
from pathlib import Path
import sys

source = Path('winter/content/wrs2-content.json')
raw = source.read_bytes()
if not 0 < len(raw) <= 65536:
    sys.exit('content must fit within 64 KiB')
data = json.loads(raw)
if (set(data) != {'schema', 'version', 'snow_particles', 'forest_density_scale'}
    or type(data['schema']) is not int or data['schema'] != 1
    or type(data['version']) is not int or not 1 <= data['version'] <= 1000000
    or type(data['snow_particles']) is not int or not 0 <= data['snow_particles'] <= 4000
    or type(data['forest_density_scale']) not in (int, float)
    or not 0.1 <= data['forest_density_scale'] <= 1.0):
    sys.exit('invalid content data')
name = f"WRS2-content-v{data['version']}.json"
Path(name).write_bytes(raw)
manifest = {'schema': 1, 'version': data['version'], 'sha256': hashlib.sha256(raw).hexdigest()}
Path('WRS2-content-manifest.json').write_text(json.dumps(manifest, separators=(',', ':')) + '\n')
print(f'{name}: {len(raw)} bytes, sha256 {manifest["sha256"]}')
