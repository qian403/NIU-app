#!/usr/bin/env python3
"""Copy the shared campus map into the iOS bundle.

The data is generated in https://github.com/NIU-Life/data (campus-map/).
Edit the generators there, never these JSON files.

    git clone https://github.com/NIU-Life/data ../niu-life-data
    python3 scripts/sync-campus-map.py ../niu-life-data          # copy
    python3 scripts/sync-campus-map.py ../niu-life-data --check  # compare only
"""
from pathlib import Path
import filecmp
import hashlib
import json
import shutil
import sys

FILES = [
    'campus.json', 'jiaose.json', 'gongxue.json', 'shixi.json', 'dianzi.json', 'shihua.json',
    'gezhi.json', 'zonghe.json', 'tuzi.json', 'dongwu.json',
    'shengzi.json', 'tiyu.json', 'xingzheng.json', 'jingde.json',
    'tongshi.json', 'yuyan.json', 'huodong.json', 'shipin.json', 'renguan.json',
]
KINDS = {'room', 'corridor', 'stairs', 'elevator', 'restroom', 'void', 'terrace'}

root = Path(__file__).resolve().parents[1]
output = root / 'Resources/CampusMap'


def validate(folder: Path) -> None:
    campus = json.loads((folder / 'campus.json').read_text())
    assert campus['attribution'], 'OpenStreetMap attribution is required (ODbL)'
    plans = {b['plan'] for b in campus['buildings'] if b.get('plan')}
    for name in FILES[1:]:
        building = json.loads((folder / name).read_text())
        assert building['id'] == name.removesuffix('.json'), name
        assert building['unit'] == 'm', name
        assert building['floors'], name
        for floor in building['floors']:
            assert floor['outline'], (name, floor['id'])
            # 分成幾塊的樓層（綜合教學大樓兩翼）另有 outlines，outline 是其中第一環。
            rings = floor.get('outlines', [floor['outline']])
            assert all(rings) and rings[0] == floor['outline'], (name, floor['id'])
            for space in floor['spaces']:
                assert space['kind'] in KINDS, (name, floor['id'], space['kind'])
                assert all(isinstance(a, str) and a for a in space.get('aka', [])), (name, floor['id'], space)
            # 獨立區域、行政區域等劃開的範圍；entrance 是該區自己的入口。
            for zone in floor.get('zones', []):
                assert zone['name'] and len(zone['polygon']) >= 3, (name, floor['id'], zone)
                if 'entrance' in zone:
                    assert len(zone['entrance']['at']) == 2 and len(zone['entrance']['toward']) == 2, (name, floor['id'])
                assert ('rect' in space) != ('polygon' in space), (name, floor['id'], space)
        plans.discard(building['id'])
    assert not plans, f'campus.json links plans that are not bundled: {plans}'


def main() -> int:
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    if len(args) != 1:
        print(__doc__)
        return 2
    shared = Path(args[0]).resolve() / 'campus-map'
    index = {b['path']: b['sha256'] for b in json.loads((shared / 'index.json').read_text())['buildings']}
    if set(index) != set(FILES):
        print(f'index.json and FILES list different maps: {sorted(set(index) ^ set(FILES))}')
        return 1
    for name in FILES:
        if hashlib.sha256((shared / name).read_bytes()).hexdigest() != index[name]:
            print(f'{name}: SHA-256 differs from index.json')
            return 1
    validate(shared)

    stale = [n for n in FILES if not (output / n).exists() or not filecmp.cmp(shared / n, output / n, shallow=False)]
    if '--check' in sys.argv:
        for name in stale:
            print(f'{name}: differs from NIU-Life/data')
        print('Campus map matches NIU-Life/data' if not stale else 'Run without --check to update')
        return 1 if stale else 0

    output.mkdir(parents=True, exist_ok=True)
    for name in FILES:
        shutil.copyfile(shared / name, output / name)
    validate(output)
    print(f'Updated {len(stale)} file(s): {", ".join(stale) or "none"}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
