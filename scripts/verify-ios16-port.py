#!/usr/bin/env python3
"""Source guards + synthetic Mach-O parser tests. NO Swift runtime execution."""
import importlib.util
import plistlib
import struct
import sys
from pathlib import Path
ROOT=Path(__file__).resolve().parent.parent
F={p: (ROOT/p).read_text() for p in [
 'project-ios16.yml','project.yml','CarCanvas/Features/Backend/WQAccess.swift',
 'CarCanvas/Features/Backend/ContainerResolver.swift','CarCanvas/Features/Backend/NeoSpringView.swift',
 'CarCanvas/Features/Compatibility/WQCompatibility.swift','CarCanvas/Features/Wallpaper/CacheWriter.swift',
 'CarCanvas/Shared/Storage/CacheEditStore.swift','CarCanvas/Features/Wallpaper/WallpaperService.swift','CarCanvas/Features/History/HistoryView.swift',
 'CarCanvas/Features/Backend/CCDiagnosticReader.h','CarCanvas/Features/Backend/CCDiagnosticReader.m',
 'CarCanvas/Features/Backend/CCAppGroup.m','scripts/build-ios16-diagnostic.sh']}
PROFILE='project-ios16.yml';WA='CarCanvas/Features/Backend/WQAccess.swift';CR='CarCanvas/Features/Backend/ContainerResolver.swift'
COMP='CarCanvas/Features/Compatibility/WQCompatibility.swift';CW='CarCanvas/Features/Wallpaper/CacheWriter.swift'
checks=[]
def add(name,fn): checks.append((name,fn))
def body(text, marker):
 s=text.index(marker); p=text.index('{',s); level=1; q=p+1
 while q<len(text) and level:
  level += (text[q]=='{')-(text[q]=='}');q+=1
 if level: raise ValueError('unbalanced method body')
 return text[p+1:q-1]
add('profile deployment16',lambda f:'IPHONEOS_DEPLOYMENT_TARGET: "16.0"' in f[PROFILE])
add('profile dedicated bundle',lambda f:'PRODUCT_BUNDLE_IDENTIFIER: com.carcanvas.ios16' in f[PROFILE])
add('profile opt-in flag',lambda f:'CARCANVAS_IOS16_TROLLSTORE' in f[PROFILE])
add('profile includes normal spec',lambda f:'  - project.yml' in f[PROFILE])
add('normal target remains26',lambda f:'IPHONEOS_DEPLOYMENT_TARGET: "26.0"' in f['project.yml'])
add('runtime exact major16',lambda f:'isIOS16Build && current.majorVersion == 16' in f[COMP])
add('formal support not claimed',lambda f:'guard !isIOS16Build else { return false }' in f[COMP])
add('signature preflight',lambda f:'!CCSignatureHasNoSandbox()' in body(f[WA],'func preflight()'))
add('signature strict bool',lambda f:'CFGetTypeID(value) == CFBooleanGetTypeID()' in f['CarCanvas/Features/Backend/CCAppGroup.m'])
add('no appgroup init on experiment',lambda f:'WQCompatibility.isIOS16Build ? nil : CCAppGroupIdentifier()' in f[WA])
add('direct prefs before group',lambda f:body(f[WA],'func withCarPlayPreferences').index('usesIOS16DirectAccess')<body(f[WA],'func withCarPlayPreferences').index('requireAppGroup()'))
add('direct final before token',lambda f:body(f[WA],'func withAccess').index('usesIOS16DirectAccess')<body(f[WA],'func withAccess').index('consume(containerPath:'))
add('scope cleanup defer',lambda f:'defer { Thread.current.threadDictionary.removeObject' in body(f[WA],'private func withIOS16DirectScope'))
add('denials not tokenized',lambda f:body(f[WA],'func probeContainerIdentifier').index('if WQCompatibility.usesIOS16DirectAccess') < body(f[WA],'func probeContainerIdentifier').index('let before = try containerIdentity') and 'directIdentity(at: candidate)' in body(f[WA],'func probeContainerIdentifier') and body(f[WA],'func probeContainerIdentifier').index('requireAppGroup()') > body(f[WA],'func probeContainerIdentifier').index('let before = try containerIdentity'))
add('stable inode mandatory',lambda f:'actual == expected' in body(f[WA],'func withAccess') and 'CCVerifyTarget' in f['CarCanvas/Features/Backend/CCDiagnosticReader.m'])
add('direct identity failure closed',lambda f:'throw error ?? CCError.outsideWhitelist(candidate) as NSError' in body(f[WA],'private func directIdentity') and 'let (identifier, identity) = try directIdentity(at: candidate)' in body(f[WA],'func probeContainerIdentifier'))
add('direct resolver first',lambda f:body(f[CR],'private func resolveUncached').index('resolveIOS16Direct()')<body(f[CR],'private func resolveUncached').index('CCContainerEnumerate('))
add('direct no private scanner',lambda f:all(x not in body(f[CR],'private func resolveIOS16Direct()') for x in ['CCContainerEnumerate(','CCLSAllContainers(','CCScanApplicationContainers(','scanForContainer()','backUpMissingOriginals(']))
add('direct listing budget',lambda f:'CCEntryLimit = 4096' in f['CarCanvas/Features/Backend/CCDiagnosticReader.m'] and '*count >= CCEntryLimit' in f['CarCanvas/Features/Backend/CCDiagnosticReader.m'] and 'systemUptime < deadline' in f[CR])
add('direct exact target ID',lambda f:'probe.identifier == WQWhitelist.carPlayWallpaperBundleID' in body(f[CR],'private func resolveIOS16Direct()'))
add('mutation gate fails on experiment',lambda f:'guard !isIOS16Build else' in body(f[COMP],'static func requireCacheMutationAllowed()'))
add('reconcile uses diagnostic reader',lambda f:'Data(contentsOf: URL(fileURLWithPath: target.path))' not in f['CarCanvas/Shared/Storage/CacheEditStore.swift'] and 'WQAccess.shared.readCacheData(' in f['CarCanvas/Shared/Storage/CacheEditStore.swift'])
for marker in ['func prepareRestores','private func apply(edit:','func overwrite(','func restore(','func clearCacheAndBackups()','private func writeVerified(']:
 add('mutation guard '+marker,lambda f,m=marker:'try WQCompatibility.requireCacheMutationAllowed()' in body(f[CW],m))
add('reload disabled',lambda f:'if !WQCompatibility.isIOS16Build {\n            webView.loadHTMLString' in f['CarCanvas/Features/Backend/NeoSpringView.swift'])
add('postbuild audit wired',lambda f:'scripts/audit-ios16-app.py --app' in f['scripts/build-ios16-diagnostic.sh'])
failed=[]
for name,fn in checks:
 try: ok=fn(F)
 except Exception as e: ok=False; print('guard error',name,e)
 if not ok: failed.append(name)
print('SOURCE GUARDS:',len(checks),'checks;',len(failed),'failures (static only)')
# Remove individual guards in memory and ensure the source guard rejects them.
mutants=[(PROFILE,'IPHONEOS_DEPLOYMENT_TARGET: "16.0"','profile deployment16'),
 (PROFILE,'PRODUCT_BUNDLE_IDENTIFIER: com.carcanvas.ios16','profile dedicated bundle'),
 (PROFILE,'CARCANVAS_IOS16_TROLLSTORE','profile opt-in flag'),
 (COMP,'isIOS16Build && current.majorVersion == 16','runtime exact major16'),
 (WA,'!CCSignatureHasNoSandbox()','signature preflight'),
 (WA,'actual == expected','stable inode mandatory'),
 ('CarCanvas/Features/Backend/CCDiagnosticReader.m','*count >= CCEntryLimit','direct listing budget'),
 (CW,'try WQCompatibility.requireCacheMutationAllowed()','mutation guard func clearCacheAndBackups()')]
kills=0
for path,token,name in mutants:
 changed=dict(F);changed[path]=changed[path].replace(token,'REMOVED_GUARD')
 try: rejected=not dict(checks)[name](changed)
 except Exception: rejected=True
 kills+=int(rejected)
 if not rejected: failed.append('source mutant survived: '+name)
print('SOURCE NEGATIVE CONTROLS:',kills,'/',len(mutants),'rejected (not compiled Swift mutants)')
ent=plistlib.loads((ROOT/'config/IOS16Diagnostic.entitlements').read_bytes())
if ent!={'com.apple.private.security.no-sandbox':True} or type(ent.get('com.apple.private.security.no-sandbox')) is not bool:failed.append('nonminimal diagnostic entitlement')
spec=importlib.util.spec_from_file_location('binary_audit',ROOT/'scripts/audit-ios16-app.py');audit=importlib.util.module_from_spec(spec);spec.loader.exec_module(audit)
def image(cmds,cpu=0x100000C):
 c=b''.join(cmds);return struct.pack('<8I',0xFEEDFACF,cpu,0,2,len(cmds),len(c),0,0)+c
def bv(minimum=0x100000,platform=2):return struct.pack('<6I',0x32,24,platform,minimum,0x120200,0)
tests=[('valid minimum',lambda:audit.parse(image([bv()]))['minimums']==[[16,0,0]]),
 ('captures too-new minimum',lambda:audit.parse(image([bv(0x1A0000)]))['minimums']==[[26,0,0]])]
for label,data in [('empty',b''),('truncated',image([bv()])[:-1]),('wrong cpu',image([bv()],7)),
 ('wrong platform',image([bv(platform=7)])),('short command',image([struct.pack('<II',0x32,8)])),
 ('zero size',image([struct.pack('<II',0x32,0)])),('overrun',image([struct.pack('<II',0x32,100)])),
 ('bad dylib string',image([struct.pack('<6I',0xC,24,100,0,0,0)]))]:
 def rejects(d=data):
  try:audit.parse(d)
  except (ValueError,struct.error,UnicodeError):return True
  return False
 tests.append((label,rejects))
for name,fn in tests:
 if not fn():failed.append('synthetic parser: '+name)
print('SYNTHETIC BINARY TESTS:',len(tests),'executed (not real iOS binaries)')
if failed:
 print('FAILED:',*failed,sep='\n');sys.exit(1)
print('PASS: static + synthetic checks only; no Swift compilation, launch or device validation.')
