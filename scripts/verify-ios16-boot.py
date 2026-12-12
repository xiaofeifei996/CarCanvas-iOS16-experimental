#!/usr/bin/env python3
"""Independent STATIC source guards and in-memory negative controls only.

No Swift/iOS execution, build, device, filesystem attack or persistence test.
Run from any directory; missing/incomplete concurrently edited sources fail closed.
These deliberately source-shaped guards are regression alarms, not a C/Swift parser
or proof of confinement against a hostile same-UID process/environment.
"""
from pathlib import Path
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
C = 'CarCanvas/Features/Compatibility/CCBootTrace.m'
H = 'CarCanvas/Features/Compatibility/CCBootTrace.h'
UI = 'CarCanvas/App/IOS16BootDiagnostic.swift'
APP = 'CarCanvas/App/CarCanvasApp.swift'
PROFILE = 'project-ios16.yml'
NORMAL = 'project.yml'
BRIDGE = 'CarCanvas/CarCanvas-Bridging-Header.h'
BUILD = 'scripts/build-ios16-diagnostic.sh'
INFO = 'CarCanvas/Info.plist'
ENT = 'config/IOS16Diagnostic.entitlements'
NORMAL_ENT = 'CarCanvas/CarCanvas.entitlements'
PATHS = [C, H, UI, APP, PROFILE, NORMAL, BRIDGE, BUILD, INFO, ENT, NORMAL_ENT]


def clean(text):
    # Keep string literals, remove comments so comments cannot satisfy guards.
    pattern = r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|//[^\n]*|/\*[\s\S]*?\*/'
    return re.sub(pattern, lambda m: ' ' if m[0].startswith(('//', '/*')) else m[0], text)


def body(text, marker):
    start = text.index('{', text.index(marker))
    depth = 1
    for match in re.finditer(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[{}]', text[start + 1:]):
        if match[0] == '{':
            depth += 1
        elif match[0] == '}':
            depth -= 1
        if depth == 0:
            return text[start + 1:start + 1 + match.start()]
    raise ValueError('incomplete body: ' + marker)


def cbody(f, marker):
    return body(clean(f[C]), marker)


def ubody(f, marker):
    return body(clean(f[UI]), marker)


def ordered(text, *tokens):
    position = 0
    for token in tokens:
        index = text.find(token, position)
        if index < 0:
            return False
        position = index + len(token)
    return True


checks = {}

def add(name, predicate):
    checks[name] = predicate


add('C opt-in constructor branch', lambda f: ordered(clean(f[C]), '#if CARCANVAS_IOS16_TROLLSTORE', '__attribute__((constructor))', '#else', '#endif'))
add('normal tracer stubs', lambda f: all(s in clean(f[C]).split('#else', 1)[1] for s in ['void CCBootTracePrepare(void) {}', '(void)stage;', 'return 0;', 'return @"";']) and '__attribute__((constructor))' not in clean(f[C]).split('#else', 1)[1])
add('profile C define', lambda f: re.search(r'^\s*GCC_PREPROCESSOR_DEFINITIONS:\s*"\$\(inherited\) CARCANVAS_IOS16_TROLLSTORE=1"\s*$', f[PROFILE], re.M) is not None)
add('profile Swift condition', lambda f: 'SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) CARCANVAS_IOS16_TROLLSTORE"' in f[PROFILE])
add('profile build4002', lambda f: 'CURRENT_PROJECT_VERSION: "4002"' in f[PROFILE])
add('normal macro absent', lambda f: 'CARCANVAS_IOS16_TROLLSTORE' not in clean(f[NORMAL]))
add('bridge exposes trace', lambda f: re.search(r'#(?:include|import)\s+"(?:Features/Compatibility/)?CCBootTrace\.h"', clean(f[BRIDGE])) is not None)
add('header fixed API', lambda f: all(s in clean(f[H]) for s in ['void CCBootTracePrepare(void);', 'void CCBootTraceMark(const char *stage);', 'int CCBootTraceIsReady(void);', 'NSString *CCBootTracePath(void);', 'NSString *CCBootTraceSnapshot(void);']))
add('constructor C only', lambda f: cbody(f, 'static void CCTraceEarliest').strip() == 'CCBootTraceMark("c_constructor_entered");')
add('early helper chain no Foundation', lambda f: not re.search(r'NS\w+|@|objc_|dispatch_|malloc\s*\(|calloc\s*\(', ''.join(cbody(f, m) for m in ['static void CCTraceEarliest', 'static void CCTraceEnqueue', 'void CCBootTraceMark'])))
add('no environment HOME fallback', lambda f: not re.search(r'\b(?:getenv|secure_getenv|setenv|putenv)\s*\(|\benviron\b', clean(f[C])) and clean(f[C]).count('NSHomeDirectory()') == 1)
add('fixed bounded C queue', lambda f: all(t in clean(f[C]) for t in ['enum { CCTraceQueueCapacity = 32, CCTraceLineCapacity = 192 };', 'static char CCTracePending[CCTraceQueueCapacity][CCTraceLineCapacity];']) and all(t in cbody(f, 'static void CCTraceEnqueue') for t in ['CCTracePendingCount < CCTraceQueueCapacity', 'length <= CCTraceLineCapacity', 'memcpy(CCTracePending[CCTracePendingCount++], line, length)']) and not re.search(r'\b(?:open|openat|write|read|fsync|CCTraceFlush|CCTraceWrite|CCTraceOpen)\s*\(', cbody(f, 'static void CCTraceEnqueue')))
add('early mark queue before disk gate', lambda f: ordered(cbody(f, 'void CCBootTraceMark'), 'CCTraceEnqueue(line);', 'if (CCTraceContainer < 0)', 'CCTraceReady = 0;', 'pthread_mutex_unlock(&CCTraceLock);', 'return;', 'CCTraceFlush();') and not re.search(r'\b(?:open|openat|write|read|fsync|CCTraceWrite|CCTraceOpen|CCTraceDirectory|CCTraceMetadataMatches)\s*\(', cbody(f, 'void CCBootTraceMark')))
add('canonical application root', lambda f: 'const char *base = "/private/var/mobile/Containers/Data/Application/";' in cbody(f, 'static int CCTraceSetHome'))
add('UUID exact length', lambda f: '!tail || strlen(tail) != 36' in cbody(f, 'static int CCTraceSetHome'))
add('UUID separator and hex validation', lambda f: all(t in cbody(f, 'static int CCTraceSetHome') for t in ['i == 8 || i == 13 || i == 18 || i == 23', "c != '-'", "c >= '0' && c <= '9'", "c >= 'a' && c <= 'f'", "c >= 'A' && c <= 'F'"]))
add('fixed canonical home formatting', lambda f: '"%s%s", base, tail' in cbody(f, 'static int CCTraceSetHome') and 'canonical[0] = 0;' in cbody(f, 'static int CCTraceSetHome') and 'CCTraceHome' not in cbody(f, 'static int CCTraceSetHome'))
add('fixed Documents and basename', lambda f: 'static const char CCTraceName[] = "carcanvas-boot.log";' in clean(f[C]) and 'openat(dir, CCTraceName, flags, 0600)' in cbody(f, 'static int CCTraceOpen') and 'openat(CCTraceContainer, "Documents", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)' in cbody(f, 'static int CCTraceDirectory'))
add('root nofollow descriptor', lambda f: 'open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)' in cbody(f, 'static int CCTraceContainerDirectory'))
add('component nofollow descriptor', lambda f: 'openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)' in cbody(f, 'static int CCTraceContainerDirectory') and 'mkdir' not in cbody(f, 'static int CCTraceContainerDirectory'))
add('mkdir final Documents only', lambda f: 'dir < 0 && errno == ENOENT && create' in cbody(f, 'static int CCTraceDirectory') and 'mkdirat(CCTraceContainer, "Documents", 0700)' in cbody(f, 'static int CCTraceDirectory') and len(re.findall(r'\bmkdirat\s*\(', clean(f[C]))) == 1 and cbody(f, 'static int CCTraceDirectory').count('openat(CCTraceContainer, "Documents", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)') == 2)
add('prepare revokes old authority first', lambda f: ordered(cbody(f, 'void CCBootTracePrepare'), 'pthread_mutex_lock(&CCTraceLock);', 'CCTraceReady = 0;', 'CCTraceHome[0] = 0;', 'if (CCTraceContainer >= 0) close(CCTraceContainer);', 'CCTraceContainer = -1;', 'NSHomeDirectory()') and 'if (container >= 0) close(container);' in cbody(f, 'void CCBootTracePrepare'))
add('bundle fixed identity before home', lambda f: ordered(cbody(f, 'void CCBootTracePrepare'), 'if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.carcanvas.ios16"] &&', 'CCTraceSetHome(NSHomeDirectory().fileSystemRepresentation, canonical)', 'container = CCTraceContainerDirectory(canonical);'))
add('metadata fixed readonly nofollow', lambda f: 'openat(container, ".com.apple.mobile_container_manager.metadata.plist",\n                    O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)' in cbody(f, 'static int CCTraceMetadataMatches'))
add('metadata regular nlink and 256KiB cap', lambda f: 'static const size_t CCTraceMetadataLimit = 256 * 1024;' in clean(f[C]) and all(t in cbody(f, 'static int CCTraceMetadataMatches') for t in ['fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1', 'st.st_size <= 0 || st.st_size > (off_t)CCTraceMetadataLimit', 'st.st_nlink == 1 && st.st_size == (off_t)expected']))
add('metadata bounded read before plist', lambda f: ordered(cbody(f, 'static int CCTraceMetadataMatches'), 'st.st_size > (off_t)CCTraceMetadataLimit', 'size_t expected = (size_t)st.st_size, done = 0;', 'malloc(expected + 1)', 'while (done < expected + 1)', 'read(fd, bytes + done, expected + 1 - done)', 'done == expected && fstat(fd, &st) == 0', 'close(fd);', '[NSData dataWithBytes:bytes length:done]', 'free(bytes);', '[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL]') and 'if (n < 0 && errno == EINTR) continue;' in cbody(f, 'static int CCTraceMetadataMatches') and 'if (n <= 0) { if (n < 0) done = expected + 1; break; }' in cbody(f, 'static int CCTraceMetadataMatches'))
add('metadata exact typed identifier', lambda f: all(t in cbody(f, 'static int CCTraceMetadataMatches') for t in ['if (![plist isKindOfClass:[NSDictionary class]]) return 0;', '[(NSDictionary *)plist objectForKey:@"MCMMetadataIdentifier"]', 'return [identifier isKindOfClass:[NSString class]] && [identifier isEqualToString:@"com.carcanvas.ios16"];']))
add('verified container commit then flush', lambda f: ordered(cbody(f, 'void CCBootTracePrepare'), 'if (container >= 0 && CCTraceMetadataMatches(container)) {', 'memcpy(CCTraceHome, canonical, strlen(canonical) + 1);', 'CCTraceContainer = container;', 'container = -1;', 'CCTraceEnqueue("stage=trace_prepare_completed\\n");', 'CCTraceFlush();') and cbody(f, 'void CCBootTracePrepare').count('CCTraceFlush();') == 1)
add('flush only authorized and retain failures', lambda f: ordered(cbody(f, 'static void CCTraceFlush'), 'CCTraceReady = 0;', 'if (CCTraceContainer < 0) return;', 'while (sent < CCTracePendingCount && CCTraceWrite(CCTracePending[sent])) ++sent;', 'CCTraceReady = CCTracePendingCount > 0 && sent == CCTracePendingCount;', 'CCTracePendingCount -= sent;', 'memmove('))
add('path and directory require authority', lambda f: 'if (CCTraceContainer < 0 || !CCTraceHome[0]) return -1;' in cbody(f, 'static int CCTraceDirectory') and '(CCTraceContainer >= 0 && CCTraceHome[0]) ?' in cbody(f, 'NSString *CCBootTracePath') and ': @"";' in cbody(f, 'NSString *CCBootTracePath'))
add('file append nonblocking nofollow', lambda f: '(writing ? O_WRONLY | O_APPEND | O_CREAT : O_RDONLY) | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC' in cbody(f, 'static int CCTraceOpen'))
add('fstat regular single link', lambda f: 'fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1' in cbody(f, 'static int CCTraceOpen'))
add('file permissions', lambda f: 'fchmod(fd, 0600) != 0' in cbody(f, 'static int CCTraceOpen'))
add('128KiB constant and open bound', lambda f: 'static const off_t CCTraceLimit = 128 * 1024;' in clean(f[C]) and 'st.st_size < 0 || st.st_size > CCTraceLimit' in cbody(f, 'static int CCTraceOpen'))
add('nonblocking advisory write lock', lambda f: 'flock(fd, LOCK_EX | LOCK_NB) == 0' in cbody(f, 'static int CCTraceWrite'))
add('rollover only at size cap', lambda f: 'if (st.st_size + n > CCTraceLimit && ftruncate(fd, 0) != 0) n = 0;' in cbody(f, 'static int CCTraceWrite') and len(re.findall(r'\bftruncate\s*\(', clean(f[C]))) == 1)
add('full-write and fsync readiness', lambda f: all(t in cbody(f, 'static int CCTraceWrite') for t in ['errno == EINTR', 'done += (size_t)w', 'done == (size_t)n && fsync(fd) == 0', 'flock(fd, LOCK_UN)']))
add('write rechecks regular single link cap', lambda f: 'S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_size >= 0 && st.st_size <= CCTraceLimit' in cbody(f, 'static int CCTraceWrite'))
add('stage clamped sanitized', lambda f: all(t in cbody(f, 'void CCBootTraceMark') for t in ['char label[97]', 'length < sizeof(label) - 1', 'c >= 32 && c <= 126', 'label[length] = 0']))
add('snapshot bounded read-only', lambda f: all(t in cbody(f, 'NSString *CCBootTraceSnapshot') for t in ['CCTraceOpen(0)', 'remaining = (size_t)CCTraceLimit', 'MIN(sizeof(buffer), remaining)', 'remaining -= (size_t)n']))
add('no launch lifecycle auto-clear', lambda f: not re.search(r'\b(?:unlink|unlinkat|remove|rename|renameat|truncate)\s*\(|O_TRUNC|removeItem|clearTrace|resetTrace', clean(f[C]) + clean(f[UI])) and not re.search(r'ftruncate|CCBootTraceSnapshot', cbody(f, 'static void CCTraceEarliest') + cbody(f, 'void CCBootTracePrepare')))
add('no interception hooks', lambda f: not re.search(r'\b(?:signal|sigaction|sigaltstack|NSSetUncaughtExceptionHandler|objc_setExceptionPreprocessor|method_exchangeImplementations|method_setImplementation|class_replaceMethod|MSHookFunction|MSHookMessageEx|fishhook|rebind_symbols|task_set_exception_ports)\s*\(', clean(f[C]) + clean(f[UI])))
add('no target cache write interfaces', lambda f: not re.search(r'/Library/Caches|/var/root|com\.apple\.carplay|CCBitmapWriter|CacheWriter|WQAccess|CCContainer', clean(f[C])))
add('diagnostic minimal entitlement unchanged', lambda f: plistlib.loads(f[ENT].encode()) == {'com.apple.private.security.no-sandbox': True})
add('normal entitlement unchanged', lambda f: plistlib.loads(f[NORMAL_ENT].encode()) == {'com.apple.security.application-groups': ['group.example.carcanvas.wq']})
add('UI conditional UIKit main', lambda f: clean(f[UI]).lstrip().startswith('#if CARCANVAS_IOS16_TROLLSTORE') and ordered(clean(f[UI]), 'import UIKit', '@main', 'UIApplicationDelegate') and clean(f[UI]).rstrip().endswith('#endif'))
add('normal main excluded', lambda f: clean(f[APP]).lstrip().startswith('#if !CARCANVAS_IOS16_TROLLSTORE') and '@main' in clean(f[APP]) and clean(f[APP]).rstrip().endswith('#endif'))
add('bootstrap UIKit before visibility', lambda f: ordered(ubody(f, 'func application(_ application:'), 'CCBootTracePrepare()', 'uikit_root_construct_before', 'IOS16BootDiagnosticViewController()', 'rootViewController = root', 'window_visible_before', 'makeKeyAndVisible()', 'window_visible_after'))
add('bootstrap no old UI or scanner', lambda f: not re.search(r'RootView\(|SettingsStore|HistoryStore|ContainerResolver|CCLog|UIHostingController|IOS16DiagnosticHostingController|\bTask\s*[{(]|DispatchQueue', ubody(f, 'func application(_ application:') + ubody(f, 'override init()') + ubody(f, 'override func viewDidLoad()')))
add('minimal SwiftUI explicit action staged', lambda f: ordered(ubody(f, 'func openMinimalSwiftUI()'), 'guard canStartTest', 'minimal_swiftui_text_construct_before', 'Text(', 'minimal_swiftui_text_construct_after', 'minimal_host_construct_before', 'IOS16DiagnosticHostingController(', 'minimal_host_construct_after'))
add('original UI explicit action staged', lambda f: ordered(ubody(f, 'func openOriginalUI()'), 'guard canStartTest', 'settings_singleton_before', 'SettingsStore.shared', 'settings_singleton_after', 'history_singleton_before', 'HistoryStore.shared', 'history_singleton_after', 'original_root_construct_before', 'RootView()', 'original_root_construct_after'))
add('manual scan explicit serial UI gate', lambda f: ordered(ubody(f, 'func scanContainer()'), 'guard canStartTest', 'scanInProgress = true', 'DispatchQueue.global', 'manual_resolver_construct_before', 'ContainerResolver()', 'manual_resolve_before', 'resolver.resolve()', 'scanInProgress = false') and '!scanInProgress && hostedKind == nil && presentedViewController == nil' in clean(f[UI]))
add('share bounded snapshot not arbitrary URL', lambda f: 'IOS16BootTrace.snapshot()' in ubody(f, 'func shareTrace()') and 'UIActivityViewController(activityItems: [text]' in ubody(f, 'func shareTrace()') and not re.search(r'URL\(|contentsOf|fileURLWithPath', ubody(f, 'func shareTrace()')))
add('filesharing diagnostic artifact only', lambda f: all(('Add :' + key + ' bool true\' "$APP/Info.plist"') in f[BUILD] and key not in f[INFO] and key not in f[NORMAL] for key in ['UIFileSharingEnabled', 'LSSupportsOpeningDocumentsInPlace']) and ordered(f[BUILD], 'APP="$WORK/DerivedData/Build/Products/Release-iphoneos/CarCanvas.app"', 'Add :UIFileSharingEnabled', 'codesign --force --sign - --generate-entitlement-der'))

# Each mutant changes only an in-memory string: repository sources are never edited.
# The named guard must reject it; an absent mutation anchor is itself a failure.
mutants = [
    (C, '#if CARCANVAS_IOS16_TROLLSTORE', '#if 1', 'C opt-in constructor branch'),
    (PROFILE, 'CARCANVAS_IOS16_TROLLSTORE=1', 'CARCANVAS_IOS16_TROLLSTORE=0', 'profile C define'),
    (PROFILE, 'SWIFT_ACTIVE_COMPILATION_CONDITIONS:', 'NOT_SWIFT_CONDITIONS:', 'profile Swift condition'),
    (NORMAL, 'name:', 'CARCANVAS_IOS16_TROLLSTORE\nname:', 'normal macro absent'),
    (C, 'CCBootTraceMark("c_constructor_entered");', 'NSHomeDirectory();', 'constructor C only'),
    (C, '/private/var/mobile/Containers/Data/Application/', '/private/var/mobile/Library/Caches/', 'canonical application root'),
    (C, 'strlen(tail) != 36', 'strlen(tail) != 0', 'UUID exact length'),
    (C, "c != '-'", "c != '/'", 'UUID separator and hex validation'),
    (C, '"carcanvas-boot.log"', '"../carcanvas-boot.log"', 'fixed Documents and basename'),
    (C, 'open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)', 'open("/", O_RDONLY)', 'root nofollow descriptor'),
    (C, 'openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)', 'openat(fd, part, O_RDONLY)', 'component nofollow descriptor'),
    (C, 'mkdirat(CCTraceContainer, "Documents", 0700)', 'mkdirat(CCTraceContainer, "Other", 0700)', 'mkdir final Documents only'),
    (C, 'O_WRONLY | O_APPEND | O_CREAT', 'O_WRONLY | O_TRUNC | O_CREAT', 'file append nonblocking nofollow'),
    (C, '(writing ? O_WRONLY | O_APPEND | O_CREAT : O_RDONLY) | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC', '(writing ? O_WRONLY | O_APPEND | O_CREAT : O_RDONLY) | O_NONBLOCK | O_CLOEXEC', 'file append nonblocking nofollow'),
    (C, 'fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size < 0 || st.st_size > CCTraceLimit', 'fstat(fd, &st) != 0 || st.st_nlink != 1 || st.st_size < 0 || st.st_size > CCTraceLimit', 'fstat regular single link'),
    (C, 'fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size < 0 || st.st_size > CCTraceLimit', 'fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 || st.st_size > CCTraceLimit', 'fstat regular single link'),
    (C, 'fchmod(fd, 0600)', 'fchmod(fd, 0666)', 'file permissions'),
    (C, '128 * 1024', '1024 * 1024', '128KiB constant and open bound'),
    (C, 'LOCK_EX | LOCK_NB', 'LOCK_EX', 'nonblocking advisory write lock'),
    (C, 'st.st_size + n > CCTraceLimit', '1', 'rollover only at size cap'),
    (C, 'fsync(fd) == 0', '1', 'full-write and fsync readiness'),
    (C, 'char label[97]', 'char label[4096]', 'stage clamped sanitized'),
    (C, 'MIN(sizeof(buffer), remaining)', 'sizeof(buffer)', 'snapshot bounded read-only'),
    (C, 'CCBootTraceMark("c_constructor_entered");', 'CCBootTraceMark("c_constructor_entered"); unlink(CCTraceHome);', 'no launch lifecycle auto-clear'),
    (C, 'CCBootTraceMark("c_constructor_entered");', 'CCBootTraceMark("c_constructor_entered"); signal(11, 0);', 'no interception hooks'),
    (C, '#include <limits.h>', '#include <limits.h>\nvoid x(void) { task_set_exception_ports(0); }', 'no interception hooks'),
    (C, '#include <limits.h>', '#include <limits.h>\nvoid x(void) { method_exchangeImplementations(0, 0); }', 'no interception hooks'),
    (C, '#include <limits.h>', '#include <limits.h>\nvoid x(void) { NSSetUncaughtExceptionHandler(0); }', 'no interception hooks'),
    (C, '"carcanvas-boot.log"', '"/Library/Caches/carcanvas-boot.log"', 'no target cache write interfaces'),
    (ENT, '<dict>', '<dict><key>get-task-allow</key><true/>', 'diagnostic minimal entitlement unchanged'),
    (UI, '#if CARCANVAS_IOS16_TROLLSTORE', '#if true', 'UI conditional UIKit main'),
    (APP, '#if !CARCANVAS_IOS16_TROLLSTORE', '#if true', 'normal main excluded'),
    (UI, 'CCBootTracePrepare()', 'CCBootTraceIsReady()', 'bootstrap UIKit before visibility'),
    (UI, 'let root = IOS16BootDiagnosticViewController()', 'let root = RootView()', 'bootstrap no old UI or scanner'),
    (UI, 'minimal_swiftui_text_construct_before', 'removed_stage', 'minimal SwiftUI explicit action staged'),
    (UI, 'settings_singleton_before', 'removed_stage', 'original UI explicit action staged'),
    (UI, 'scanInProgress = true', 'scanInProgress = false', 'manual scan explicit serial UI gate'),
    (UI, 'activityItems: [text]', 'activityItems: [URL(fileURLWithPath: path)]', 'share bounded snapshot not arbitrary URL'),
    (BUILD, 'Add :UIFileSharingEnabled bool true', 'Add :UIFileSharingEnabled bool false', 'filesharing diagnostic artifact only'),
    (INFO, '<dict>', '<dict><key>UIFileSharingEnabled</key><true/>', 'filesharing diagnostic artifact only'),
]


# New-path mutants target exact source anchors, never a compiled program.
mutants += [
    (C, 'CCBootTraceMark("c_constructor_entered");', 'getenv("HOME"); CCBootTraceMark("c_constructor_entered");', 'no environment HOME fallback'),
    (C, 'CCTraceQueueCapacity = 32', 'CCTraceQueueCapacity = 3200', 'fixed bounded C queue'),
    (C, 'if (CCTraceContainer < 0) {', 'if (0) {', 'early mark queue before disk gate'),
    (C, 'CCTraceHome[0] = 0;', '(void)0;', 'prepare revokes old authority first'),
    (C, 'if (CCTraceContainer >= 0) close(CCTraceContainer);', '(void)0;', 'prepare revokes old authority first'),
    (C, 'CCTraceContainer = -1;\n    char canonical', 'CCTraceContainer = 0;\n    char canonical', 'prepare revokes old authority first'),
    (C, 'if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.carcanvas.ios16"] &&', 'if (YES &&', 'bundle fixed identity before home'),
    (C, 'O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC', 'O_RDONLY | O_NONBLOCK | O_CLOEXEC', 'metadata fixed readonly nofollow'),
    (C, 'CCTraceMetadataLimit = 256 * 1024', 'CCTraceMetadataLimit = 256 * 1024 * 1024', 'metadata regular nlink and 256KiB cap'),
    (C, 'st.st_nlink == 1 && st.st_size == (off_t)expected', 'st.st_size == (off_t)expected', 'metadata regular nlink and 256KiB cap'),
    (C, 'read(fd, bytes + done, expected + 1 - done)', 'read(fd, bytes + done, expected + 100 - done)', 'metadata bounded read before plist'),
    (C, 'if (![plist isKindOfClass:[NSDictionary class]]) return 0;', '(void)0;', 'metadata exact typed identifier'),
    (C, 'return [identifier isKindOfClass:[NSString class]] &&', 'return', 'metadata exact typed identifier'),
    (C, 'if (container >= 0 && CCTraceMetadataMatches(container)) {', 'if (container >= 0) {', 'verified container commit then flush'),
    (C, 'while (sent < CCTracePendingCount && CCTraceWrite(CCTracePending[sent])) ++sent;', 'sent = CCTracePendingCount;', 'flush only authorized and retain failures'),
    (C, '(CCTraceContainer >= 0 && CCTraceHome[0]) ?', 'YES ?', 'path and directory require authority'),
    (C, 'S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_size >= 0 && st.st_size <= CCTraceLimit', 'st.st_size >= 0', 'write rechecks regular single link cap'),
]


def accepts(predicate, files):
    try:
        return bool(predicate(files))
    except Exception:
        return False


def main():
    try:
        files = {path: (ROOT / path).read_text() for path in PATHS}
    except (OSError, UnicodeError) as error:
        print('FAIL: missing/incomplete source snapshot:', error)
        return 1
    failures = [name for name, predicate in checks.items() if not accepts(predicate, files)]
    print(f'STATIC BOOT GUARDS: {len(checks)} checks; {len(failures)} failures')
    killed = 0
    for path, before, after, name in mutants:
        if before not in files[path]:
            failures.append('negative control anchor missing: ' + name)
            continue
        changed = dict(files)
        changed[path] = changed[path].replace(before, after, 1)
        if not accepts(checks[name], changed):
            killed += 1
        else:
            failures.append('negative control survived: ' + name)
    print(f'IN-MEMORY NEGATIVE CONTROLS: {killed}/{len(mutants)} rejected')
    if failures:
        print('FAILED:', *failures, sep='\n- ')
        return 1
    print('PASS: static source checks only; no Swift compilation, iOS launch, device or persistence validation.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
