#!/usr/bin/env bash
# macOS + Xcode only. This builds an AD-HOC signed TrollStore diagnostic IPA,
# not an enterprise/AltStore release and not a proven iOS16 wallpaper editor.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
for cmd in xcodebuild xcodegen codesign python3; do
  command -v "$cmd" >/dev/null || { echo "Required command missing: $cmd" >&2; exit 1; }
done
[ "$(uname -s)" = Darwin ] || { echo 'macOS with Xcode is required' >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo 'Refusing to build from a dirty source tree' >&2; exit 1; }
python3 scripts/verify-repository.py
python3 scripts/verify-ios16-port.py
python3 scripts/verify-ios16-boot.py
python3 scripts/test-ios16-audit.py
BUILD_COMMIT="$(git rev-parse HEAD)"
# Generate the project in a separate source snapshot, never over the user's project.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/carcanvas-ios16.XXXXXX")"
OUT="$ROOT/artifacts-ios16"
mkdir -p "$OUT"
collect_logs() {
  if [ -d "$WORK" ]; then
    mkdir -p "$ROOT/diagnostic-build-logs"
    for file in xcodebuild.log build-settings.json codesign.log codesign-verify.log signed-entitlements.plist ios16-binary-audit.json; do
      [ ! -f "$WORK/$file" ] || cp "$WORK/$file" "$ROOT/diagnostic-build-logs/$file"
    done
  fi
  echo "Build workspace retained for inspection: $WORK"
}
trap 'status=$?; trap - EXIT; collect_logs; exit "$status"' EXIT
python3 - "$ROOT" "$WORK/Source" <<'PY'
import pathlib, shutil, subprocess, sys
root, destination = map(pathlib.Path, sys.argv[1:])
files = subprocess.check_output(['git','-C',str(root),'ls-files','--cached','--others','--exclude-standard','-z']).split(b'\0')
for raw in set(files):
    if not raw: continue
    relative = pathlib.Path(raw.decode('utf-8'))
    source = root / relative
    if relative.is_absolute() or '..' in relative.parts or source.is_symlink():
        raise SystemExit('Unsafe source snapshot entry')
    target = destination / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)
PY
cd "$WORK/Source"
xcodegen generate --spec project-ios16.yml
xcodebuild -project CarCanvas.xcodeproj -scheme CarCanvas -configuration Release \
  -destination 'generic/platform=iOS' -showBuildSettings -json > "$WORK/build-settings.json"
python3 - "$WORK/build-settings.json" <<'PY'
import json, sys
rows = [r['buildSettings'] for r in json.load(open(sys.argv[1])) if r.get('target') == 'CarCanvas']
if len(rows) != 1: raise SystemExit('Expected one CarCanvas build-settings entry')
s = rows[0]
for key, expected in {'IPHONEOS_DEPLOYMENT_TARGET':'16.0', 'PRODUCT_BUNDLE_IDENTIFIER':'com.carcanvas.ios16', 'CODE_SIGN_ENTITLEMENTS':'config/IOS16Diagnostic.entitlements', 'ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES':'YES', 'CURRENT_PROJECT_VERSION':'4002'}.items():
    if s.get(key) != expected: raise SystemExit(f'Unexpected {key}: {s.get(key)!r}')
if 'CARCANVAS_IOS16_TROLLSTORE' not in s.get('SWIFT_ACTIVE_COMPILATION_CONDITIONS','').split():
    raise SystemExit('Experimental Swift compile flag missing from effective settings')
if 'CARCANVAS_IOS16_TROLLSTORE=1' not in s.get('GCC_PREPROCESSOR_DEFINITIONS','').split():
    raise SystemExit('Experimental C compile flag missing from effective settings')
PY
xcodebuild -project CarCanvas.xcodeproj -scheme CarCanvas -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$WORK/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build \
  > "$WORK/xcodebuild.log" 2>&1 || { cat "$WORK/xcodebuild.log" >&2; exit 1; }
APP="$WORK/DerivedData/Build/Products/Release-iphoneos/CarCanvas.app"
[ -d "$APP" ] || { echo 'Build did not produce CarCanvas.app' >&2; exit 1; }
for lang in en ja zh-Hans; do
  mkdir -p "$APP/$lang.lproj"
  for name in Localizable.strings InfoPlist.strings; do
    plutil -convert binary1 -o "$APP/$lang.lproj/$name" "CarCanvas/Resources/$lang.lproj/$name"
  done
done
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName CarCanvas 16 Test' "$APP/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :UIFileSharingEnabled bool true' "$APP/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :LSSupportsOpeningDocumentsInPlace bool true' "$APP/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CarCanvasBuildCommit string $BUILD_COMMIT" "$APP/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CarCanvasDiagnosticReadOnly bool true' "$APP/Info.plist"
# Xcode may embed compatibility Swift libraries. Sign nested images first.
python3 - "$APP" <<'PY'
import subprocess, sys
from pathlib import Path
app=Path(sys.argv[1])
for p in sorted(app.rglob('*')):
    if p.is_file() and p.suffix == '.dylib':
        subprocess.run(['codesign','--force','--sign','-',str(p)],check=True)
PY
codesign --force --sign - --generate-entitlement-der \
  --entitlements config/IOS16Diagnostic.entitlements "$APP"
if codesign --verify --deep --strict --verbose=2 "$APP" > "$WORK/codesign-verify.log" 2>&1; then
  echo 'codesign_verify_exit=0' >> "$WORK/codesign-verify.log"
else
  status=$?
  echo "codesign_verify_exit=$status" >> "$WORK/codesign-verify.log"
  cat "$WORK/codesign-verify.log" >&2
  exit "$status"
fi
codesign -d --entitlements :- "$APP" > "$WORK/signed-entitlements.plist" 2> "$WORK/codesign.log"
python3 scripts/audit-ios16-app.py --app "$APP" --entitlements "$WORK/signed-entitlements.plist" \
  --report "$WORK/ios16-binary-audit.json"
# Publish only after structural audit succeeds. Old outputs are not removed.
python3 - "$APP" "$OUT" <<'PY'
import hashlib, pathlib, sys, zipfile
app,out=map(pathlib.Path,sys.argv[1:]); dest=out/'CarCanvas-2.0.2-ios16-readonly-test.ipa'
if dest.exists():
    raise SystemExit('Refusing to overwrite an existing IPA; move it aside first.')
tmp=dest.with_suffix('.ipa.partial')
with zipfile.ZipFile(tmp,'x',zipfile.ZIP_DEFLATED) as z:
    z.writestr('Payload/','')
    for p in sorted(app.rglob('*')):
        if p.is_file(): z.write(p,'Payload/CarCanvas.app/'+str(p.relative_to(app)))
with zipfile.ZipFile(tmp) as z:
    if z.testzip() is not None: raise SystemExit('IPA CRC failed')
tmp.rename(dest)
print(dest)
print('SHA256',hashlib.sha256(dest.read_bytes()).hexdigest())
PY
cp "$WORK/ios16-binary-audit.json" "$OUT/ios16-binary-audit.json"
echo 'Diagnostic build only. Launch and permissions still require device testing.'
