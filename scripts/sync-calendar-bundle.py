#!/usr/bin/env python3
"""Update calendar-data/ (mirror) and the app/widget offline snapshot from NIU-Life/data.
Data-only publications need not run this; run before an app release to refresh its offline fallback.

    git clone https://github.com/NIU-Life/data ../niu-life-data
    python3 scripts/sync-calendar-bundle.py ../niu-life-data
    python3 scripts/sync-calendar-bundle.py                  # snapshot only, from calendar-data/
"""
from pathlib import Path
import json
import shutil
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'calendar-data/scripts'))
from validate import validate

if len(sys.argv) > 1:
    shared = Path(sys.argv[1]).resolve() / 'calendar'
    for path in [shared / 'index.json', *sorted((shared / 'years').glob('*.json'))]:
        shutil.copyfile(path, root / 'calendar-data' / path.relative_to(shared))
    subprocess.run([sys.executable, str(root / 'calendar-data/scripts/build_review.py')], check=True)

for result in validate():
    print(result)
source = root / 'calendar-data'
output = root / 'Resources/AcademicCalendar'
index = json.loads((source / 'index.json').read_text())
output.mkdir(parents=True, exist_ok=True)
for entry in index['calendars']:
    target = output / entry['path']
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source / entry['path'], target)
shutil.copyfile(source / 'index.json', output / 'index.json')
print('Updated shared app/widget offline snapshot')
