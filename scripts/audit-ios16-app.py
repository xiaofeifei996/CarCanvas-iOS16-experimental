#!/usr/bin/env python3
"""Conservative post-build gate, NOT an iOS 16 launch/ABI proof."""
import argparse
import json
import plistlib
import struct
from pathlib import Path

MAGIC = b'\xcf\xfa\xed\xfe'
OTHER = (b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xfe\xed\xfa\xce', b'\xce\xfa\xed\xfe', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca')
STRONG = {0xC, 0x8000001F, 0x80000023, 0x20}

def version(v):
    return [v >> 16, (v >> 8) & 255, v & 255]

def parse(data):
    if len(data) < 32 or data[:4] != MAGIC:
        raise ValueError('expected thin little-endian Mach-O 64')
    _, cpu, _, _, count, size, _, _ = struct.unpack_from('<8I', data)
    if cpu != 0x100000C:
        raise ValueError('expected arm64 image')
    end = 32 + size
    if end > len(data) or count > 10000:
        raise ValueError('invalid load-command region')
    result = {'minimums': [], 'dependencies': [], 'rpaths': []}
    pos = 32
    for _ in range(count):
        if pos + 8 > end:
            raise ValueError('truncated load command')
        cmd, length = struct.unpack_from('<II', data, pos)
        if length < 8 or length % 4 or pos + length > end:
            raise ValueError('invalid load-command size')
        def string_at(offset):
            if offset < 8 or offset >= length:
                raise ValueError('invalid string offset')
            raw = data[pos + offset:pos + length]
            if b'\0' not in raw:
                raise ValueError('unterminated load-command string')
            return raw.split(b'\0', 1)[0].decode('utf-8')
        if cmd == 0x32:
            if length < 24:
                raise ValueError('short LC_BUILD_VERSION')
            platform, minimum = struct.unpack_from('<II', data, pos + 8)
            if platform != 2:
                raise ValueError('not an iOS device image')
            result['minimums'].append(version(minimum))
        elif cmd == 0x25:
            if length < 16:
                raise ValueError('short LC_VERSION_MIN_IPHONEOS')
            result['minimums'].append(version(struct.unpack_from('<I', data, pos + 8)[0]))
        elif cmd in STRONG or cmd == 0x80000018:
            if length < 24:
                raise ValueError('short dylib command')
            result['dependencies'].append({'path': string_at(struct.unpack_from('<I', data, pos + 8)[0]), 'strong': cmd in STRONG})
        elif cmd == 0x8000001C:
            if length < 12:
                raise ValueError('short LC_RPATH')
            result['rpaths'].append(string_at(struct.unpack_from('<I', data, pos + 8)[0]))
        pos += length
    if pos != end:
        raise ValueError('load-command total mismatch')
    return result

def audit(app, entitlements=None):
    app = Path(app).resolve()
    errors, images = [], {}
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    for key, expected in [('CFBundleIdentifier', 'com.carcanvas.ios16'), ('MinimumOSVersion', '16.0')]:
        if info.get(key) != expected:
            errors.append(f'{key}: expected {expected}, got {info.get(key)}')
    if entitlements is not None:
        ent = plistlib.loads(Path(entitlements).read_bytes())
        if ent != {'com.apple.private.security.no-sandbox': True} or type(ent.get('com.apple.private.security.no-sandbox')) is not bool:
            errors.append('signature entitlement set is not the exact diagnostic set')
    for path in app.rglob('*'):
        if path.is_symlink():
            errors.append('unexpected bundle symlink: ' + str(path.relative_to(app)))
            continue
        if not path.is_file():
            continue
        with path.open('rb') as f:
            magic = f.read(4)
        if magic in OTHER:
            errors.append('unsupported Mach-O format: ' + str(path.relative_to(app)))
        elif magic == MAGIC:
            try:
                item = parse(path.read_bytes())
                if not item['minimums'] or any(v > [16, 0, 0] for v in item['minimums']):
                    errors.append('minimum OS exceeds 16.0 or is missing: ' + str(path.relative_to(app)))
                images[path.resolve()] = item
            except (ValueError, struct.error, UnicodeError) as e:
                errors.append(str(path.relative_to(app)) + ': ' + str(e))
    main = app / info.get('CFBundleExecutable', '')
    if main.resolve() not in images:
        errors.append('main executable is missing or invalid')
    def expand(raw, image):
        return Path(raw.replace('@executable_path', str(main.parent)).replace('@loader_path', str(image.parent))).resolve()
    for path, item in images.items():
        rpaths = item['rpaths'] + images.get(main.resolve(), {}).get('rpaths', [])
        for dependency in item['dependencies']:
            name = dependency['path']
            if not dependency['strong']:
                continue
            if 'libswift_DarwinFoundation1.dylib' in name:
                errors.append('known-incompatible Swift dependency: ' + name)
            if name.startswith(('/System/Library/', '/usr/lib/')):
                continue  # System ABI/symbol availability still needs device testing.
            candidates = [expand(p + '/' + name[7:], path) for p in rpaths] if name.startswith('@rpath/') else [expand(name, path)]
            if not any(p in images for p in candidates):
                errors.append('unresolved non-system strong dependency: ' + name)
    return {'passed': not errors, 'errors': errors, 'bundle': info.get('CFBundleIdentifier'),
            'images': {str(p.relative_to(app)): v for p, v in images.items()},
            'limits': 'Structural/dependency gate only; not a full iOS16 system symbol, signing trust, launch, permission or CarPlay test.'}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--entitlements', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    result = audit(args.app, args.entitlements)
    text = json.dumps(result, ensure_ascii=False, indent=2)
    if args.report:
        args.report.write_text(text + '\n')
    print(text)
    return 0 if result['passed'] else 1

if __name__ == '__main__':
    raise SystemExit(main())
