#!/usr/bin/env python3
"""Add the private voice packs to a built VaaniDub.ipa.

usage: inject_voices.py VaaniDub.ipa voices-pack.zip out.ipa
voices-pack.zip holds a top-level voices/ tree:
  voices/espeak-ng-data/...            (shared)
  voices/<pack>/<model>.onnx + tokens.txt   (rohan, pratham, vaani, ...)
Everything ends up in Payload/VaaniDub.app/voices/. Sideloadly signs it when installing.
"""
import sys, zipfile

src, pack, out = sys.argv[1:4]
with zipfile.ZipFile(pack) as p:
    files = {
        n: p.read(n) for n in p.namelist()
        if not n.endswith('/') and not n.startswith('__MACOSX/') and '/._' not in n and not n.endswith('/.DS_Store')
    }
assert any(n.startswith('voices/espeak-ng-data/') for n in files), 'voices/espeak-ng-data missing'
packs = sorted({n.split('/')[1] for n in files if n.startswith('voices/') and n.endswith('/tokens.txt')})
assert packs, 'no voice pack (voices/<name>/tokens.txt) found'
for pk in packs:
    assert any(f.startswith(f'voices/{pk}/') and f.lower().endswith('.onnx') for f in files), f'no .onnx model in voices/{pk}/'
with zipfile.ZipFile(src) as zi, zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as zo:
    app = next(n.split('/')[1] for n in zi.namelist() if n.startswith('Payload/') and n.count('/') >= 2)
    for item in zi.infolist():
        if f'Payload/{app}/voices/' in item.filename or f'Payload/{app}/vaani/' in item.filename:
            continue
        zo.writestr(item, zi.read(item.filename))
    for k, data in files.items():
        zo.writestr(f'Payload/{app}/{k}', data)
print('wrote', out, 'packs:', ', '.join(packs), '-', len(files), 'files')
