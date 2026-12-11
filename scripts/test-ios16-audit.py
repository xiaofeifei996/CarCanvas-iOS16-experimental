#!/usr/bin/env python3
"""End-to-end SYNTHETIC bundle controls; no real Swift build or iOS execution."""
import importlib.util
import plistlib
import struct
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location('audit', Path(__file__).with_name('audit-ios16-app.py'))
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

def image(minimum=0x100000, deps=(), rpaths=()):
    commands = [struct.pack('<6I', 0x32, 24, 2, minimum, 0x120500, 0)]
    for name, strong in deps:
        name = name.encode() + b'\0'
        size = (24 + len(name) + 7) // 8 * 8
        commands.append(struct.pack('<6I', 0xC if strong else 0x80000018, size, 24, 0, 0, 0) + name + b'\0' * (size - 24 - len(name)))
    for name in rpaths:
        name = name.encode() + b'\0'
        size = (12 + len(name) + 7) // 8 * 8
        commands.append(struct.pack('<3I', 0x8000001C, size, 12) + name + b'\0' * (size - 12 - len(name)))
    payload = b''.join(commands)
    return struct.pack('<8I', 0xFEEDFACF, 0x100000C, 0, 2, len(commands), len(payload), 0, 0) + payload

count = 0

def run(label, prepare=None, expected=True, error=None, ent=None):
    global count
    with tempfile.TemporaryDirectory() as root:
        root = Path(root)
        app = root / 'Test.app'
        app.mkdir()
        info = {'CFBundleIdentifier': 'com.carcanvas.ios16', 'MinimumOSVersion': '16.0', 'CFBundleExecutable': 'CarCanvas'}
        (app / 'Info.plist').write_bytes(plistlib.dumps(info))
        (app / 'CarCanvas').write_bytes(image())
        entitlement = root / 'entitlements.plist'
        entitlement.write_bytes(plistlib.dumps(ent if ent is not None else {'com.apple.private.security.no-sandbox': True}))
        if prepare:
            prepare(app)
        result = audit.audit(app, entitlement)
        if result['passed'] != expected or (error and not any(error in item for item in result['errors'])):
            raise RuntimeError(f'{label}: unexpected result {result}')
        print('PASS synthetic bundle:', label)
        count += 1

def embedded(app, minimum=0x100000, filename='libUnit.dylib'):
    directory = app / 'Frameworks'
    directory.mkdir()
    (directory / filename).write_bytes(image(minimum=minimum))
    (app / 'CarCanvas').write_bytes(image(deps=[('@rpath/' + filename, True)], rpaths=['@executable_path/Frameworks']))

def change_info(app, key, value):
    path = app / 'Info.plist'
    info = plistlib.loads(path.read_bytes())
    info[key] = value
    path.write_bytes(plistlib.dumps(info))

run('minimal baseline')
run('original missing library', lambda p: (p / 'CarCanvas').write_bytes(image(deps=[('/usr/lib/swift/libswift_DarwinFoundation1.dylib', True)])), False, 'known-incompatible')
run('new minimum', lambda p: (p / 'CarCanvas').write_bytes(image(minimum=0x1A0000)), False, 'minimum OS exceeds')
run('wrong plist minimum', lambda p: change_info(p, 'MinimumOSVersion', '26.0'), False, 'MinimumOSVersion')
run('wrong bundle', lambda p: change_info(p, 'CFBundleIdentifier', 'com.carcanvas.wq'), False, 'CFBundleIdentifier')
run('missing main', lambda p: (p / 'CarCanvas').unlink(), False, 'main executable')
run('unresolved rpath', lambda p: (p / 'CarCanvas').write_bytes(image(deps=[('@rpath/libAbsent.dylib', True)], rpaths=['@executable_path/Frameworks'])), False, 'unresolved non-system')
run('weak missing dependency allowed', lambda p: (p / 'CarCanvas').write_bytes(image(deps=[('@rpath/libOptional.dylib', False)])))
run('embedded dependency resolved', embedded)
run('embedded minimum too new', lambda p: embedded(p, minimum=0x1A0000), False, 'minimum OS exceeds')
run('unrecognized fat nested image', lambda p: (p / 'nested').write_bytes(b'\xca\xfe\xba\xbe' + b'\0' * 100), False, 'unsupported Mach-O')
run('bundle symlink', lambda p: (p / 'link').symlink_to('CarCanvas'), False, 'unexpected bundle symlink')
run('entitlement integer rejected', expected=False, error='entitlement', ent={'com.apple.private.security.no-sandbox': 1})
run('extra entitlement rejected', expected=False, error='entitlement', ent={'com.apple.private.security.no-sandbox': True, 'platform-application': True})
run('missing entitlement rejected', expected=False, error='entitlement', ent={})
print(f'{count} / {count} synthetic bundle controls passed; no real binary launch or Swift execution.')
