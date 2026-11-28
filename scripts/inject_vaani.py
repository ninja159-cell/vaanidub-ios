#!/usr/bin/env python3
"""Add the private Vaani voice model to a built VaaniDub.ipa.

usage: inject_vaani.py VaaniDub.ipa vaani-pack.zip out.ipa
vaani-pack.zip must contain: *.onnx, tokens.txt, espeak-ng-data/ (any top folder is fine).
The files end up in Payload/VaaniDub.app/vaani/. Sideloadly signs them when installing.
"""
import sys, zipfile

src, pack, out = sys.argv[1:4]
with zipfile.ZipFile(pack) as p:
    names = [n for n in p.namelist() if not n.endswith('/')]
    # strip a common top folder, if any
    tops = {n.split('/')[0] for n in names}
    strip = (next(iter(tops)) + '/') if len(tops) == 1 and all('/' in n for n in names) else ''
    files = {n[len(strip):]: p.read(n) for n in names}
need = ['tokens.txt']
assert all(k in files for k in need), 'tokens.txt missing'
assert any(k.endswith('.onnx') and '/' not in k for k in files), 'model .onnx missing'
assert any(k.startswith('espeak-ng-data/') for k in files), 'espeak-ng-data missing'
with zipfile.ZipFile(src) as zi, zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as zo:
    app = next(n.split('/')[1] for n in zi.namelist() if n.startswith('Payload/') and n.count('/') >= 2)
    for item in zi.infolist():
        if f'Payload/{app}/vaani/' in item.filename:
            continue
        zo.writestr(item, zi.read(item.filename))
    for k, data in files.items():
        zo.writestr(f'Payload/{app}/vaani/{k}', data)
print('wrote', out, 'with', len(files), 'voice files')
