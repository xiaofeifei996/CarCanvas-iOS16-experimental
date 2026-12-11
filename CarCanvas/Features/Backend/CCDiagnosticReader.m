// SPDX-License-Identifier: GPL-3.0-or-later
// CarCanvas. Existing project and third-party copyright notices are unchanged.
#import "CCDiagnosticReader.h"
#import <sys/stat.h>
#import <sys/xattr.h>
#import <fcntl.h>
#import <dirent.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>
#import <time.h>

NSErrorDomain const CCDiagnosticReaderErrorDomain = @"CCDiagnosticReaderErrorDomain";
static NSString * const CCRoot = @"/private/var/mobile/Containers/Data/Application";
static NSString * const CCTarget = @"com.apple.CarPlayWallpaper";
static const NSUInteger CCEntryLimit = 4096;
static const off_t CCFileLimit = 256 * 1024 * 1024;
static const off_t CCMetadataLimit = 256 * 1024;
static const int CCDirectoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
static const int CCFileFlags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC;

typedef struct { struct timespec start; } CCContext;

static void CCFail(NSError **error, CCDiagnosticReaderError code, NSString *message)
{
    if (error) *error = [NSError errorWithDomain:CCDiagnosticReaderErrorDomain code:code
                                       userInfo:@{NSLocalizedDescriptionKey: message}];
}

static void CCPOSIX(NSError **error, int code, NSString *operation)
{
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{
        NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@: %s (errno %d)",
                                    operation, strerror(code), code]}];
}

static BOOL CCStart(CCContext *context, NSError **error)
{
    if (error) *error = nil;
    if (clock_gettime(CLOCK_MONOTONIC, &context->start) == 0) return YES;
    CCPOSIX(error, errno, @"Start diagnostic budget");
    return NO;
}

// A soft budget only: no promise to interrupt a syscall stalled in the kernel.
static BOOL CCBudget(CCContext *context, NSError **error)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) {
        CCPOSIX(error, errno, @"Check diagnostic budget");
        return NO;
    }
    double elapsed = (double)(now.tv_sec - context->start.tv_sec)
                   + (double)(now.tv_nsec - context->start.tv_nsec) / 1e9;
    if (elapsed < 20.0) return YES;
    CCFail(error, CCDiagnosticReaderErrorTimeout, @"Diagnostic exceeded its soft 20 second budget.");
    return NO;
}

static BOOL CCUUID(NSString *name)
{
    if (name.length != 36) return NO;
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:name];
    return uuid && [uuid.UUIDString caseInsensitiveCompare:name] == NSOrderedSame;
}

static NSString *CCCanonical(NSString *path, NSError **error)
{
    if (![path isKindOfClass:[NSString class]]) {
        CCFail(error, CCDiagnosticReaderErrorInvalidInput, @"Container must be a string.");
        return nil;
    }
    NSString *canonical = [path hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:path] : path;
    if ([canonical hasSuffix:@"/"]) canonical = [canonical substringToIndex:canonical.length - 1];
    NSString *prefix = [CCRoot stringByAppendingString:@"/"];
    if ([canonical hasPrefix:prefix] && CCUUID([canonical substringFromIndex:prefix.length])) return canonical;
    CCFail(error, CCDiagnosticReaderErrorInvalidInput, @"Only a direct Application UUID container is allowed.");
    return nil;
}

static BOOL CCStat(int fd, struct stat *info, NSError **error)
{
    if (fstat(fd, info) == 0) return YES;
    CCPOSIX(error, errno, @"fstat diagnostic descriptor");
    return NO;
}

// Both mtime and ctime are compared at Darwin's full timestamp resolution.
static BOOL CCSame(struct stat a, struct stat b)
{
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode
        && a.st_size == b.st_size
        && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec
        && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
        && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec
        && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec;
}

static int CCChildDirectory(int parent, NSString *name, BOOL allowMissing, BOOL *missing,
                            CCContext *context, NSError **error)
{
    if (missing) *missing = NO;
    if (!CCBudget(context, error)) return -1;
    int fd = openat(parent, name.fileSystemRepresentation, CCDirectoryFlags);
    if (fd < 0) {
        int code = errno;
        if (allowMissing && code == ENOENT) { if (missing) *missing = YES; }
        else CCPOSIX(error, code, [@"Open fixed directory " stringByAppendingString:name]);
        return -1;
    }
    struct stat info;
    if (!CCStat(fd, &info, error)) { close(fd); return -1; }
    if (!S_ISDIR(info.st_mode)) {
        close(fd);
        CCFail(error, CCDiagnosticReaderErrorInvalidFile, @"Fixed directory is not a directory.");
        return -1;
    }
    return fd;
}

// Never open /var itself: its legitimate symlink must not defeat O_NOFOLLOW.
static int CCOpenRoot(CCContext *context, NSError **error)
{
    if (!CCBudget(context, error)) return -1;
    int fd = open("/", CCDirectoryFlags);
    if (fd < 0) { CCPOSIX(error, errno, @"Open trusted / root"); return -1; }
    for (NSString *part in @[@"private", @"var", @"mobile", @"Containers", @"Data", @"Application"]) {
        int next = CCChildDirectory(fd, part, NO, NULL, context, error);
        close(fd);
        if (next < 0) return -1;
        fd = next;
    }
    return fd;
}

static int CCOpenContainer(NSString *path, CCContext *context, NSError **error)
{
    NSString *canonical = CCCanonical(path, error);
    if (!canonical) return -1;
    int root = CCOpenRoot(context, error);
    if (root < 0) return -1;
    int fd = CCChildDirectory(root, canonical.lastPathComponent, NO, NULL, context, error);
    close(root);
    return fd;
}

static NSData *CCReadRegular(int fd, off_t limit, BOOL allowEmpty, CCContext *context, NSError **error)
{
    struct stat before, after;
    if (!CCStat(fd, &before, error)) return nil;
    if (!S_ISREG(before.st_mode) || before.st_size < 0 || before.st_size > limit
        || (!allowEmpty && before.st_size == 0)) {
        CCFail(error, CCDiagnosticReaderErrorInvalidFile, @"Expected a nonempty bounded regular file.");
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)before.st_size];
    NSUInteger offset = 0;
    while (offset < data.length) {
        if (!CCBudget(context, error)) return nil;
        size_t chunk = MIN((NSUInteger)(1024 * 1024), data.length - offset);
        ssize_t count = read(fd, (char *)data.mutableBytes + offset, chunk);
        if (count < 0) {
            int code = errno;
            if (code == EINTR) continue;
            CCPOSIX(error, code, @"Read diagnostic file");
            return nil;
        }
        if (count == 0) {
            CCFail(error, CCDiagnosticReaderErrorChanged, @"File ended before its advertised size.");
            return nil;
        }
        offset += (NSUInteger)count;
    }
    if (!CCBudget(context, error) || !CCStat(fd, &after, error)) return nil;
    if (!CCSame(before, after)) {
        CCFail(error, CCDiagnosticReaderErrorChanged, @"File inode, size, type or timestamps changed while reading.");
        return nil;
    }
    return data;
}

static BOOL CCMergeIdentifier(NSString **identity, NSString *candidate, NSError **error)
{
    if (*identity && ![*identity isEqualToString:candidate]) {
        CCFail(error, CCDiagnosticReaderErrorIdentity, @"Conflicting container identities; refusing access.");
        return NO;
    }
    *identity = candidate;
    return YES;
}

// Matches CCContainerScanner's UTF-8 flat / identifier: line formats, but checks
// every readable identity source (and every identifier: line) for contradictions.
static NSString *CCParseXattr(NSData *data, NSError **error)
{
    NSString *value = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSMutableCharacterSet *ignored = [[NSCharacterSet whitespaceAndNewlineCharacterSet] mutableCopy];
    [ignored addCharactersInRange:NSMakeRange(0, 1)];
    NSString *identity = nil;
    for (NSString *line in [value componentsSeparatedByString:@"\n"]) {
        NSString *text = [line stringByTrimmingCharactersInSet:ignored];
        if (![text hasPrefix:@"identifier:"]) continue;
        NSString *candidate = [[text substringFromIndex:11] stringByTrimmingCharactersInSet:ignored];
        if (!candidate.length) {
            CCFail(error, CCDiagnosticReaderErrorIdentity, @"Empty xattr identifier: line.");
            return nil;
        }
        if (!CCMergeIdentifier(&identity, candidate, error)) return nil;
    }
    if (identity) return identity;
    NSString *flat = [value stringByTrimmingCharactersInSet:ignored];
    if (flat.length && ![flat containsString:@":"] && ![flat containsString:@"\n"]) return flat;
    CCFail(error, CCDiagnosticReaderErrorIdentity, @"Container identity xattr has unrecognized UTF-8 format.");
    return nil;
}

static NSString *CCIdentity(int fd, CCContext *context, NSError **error)
{
    struct stat before, after;
    if (!CCStat(fd, &before, error)) return nil;
    NSString *identity = nil;
    for (NSString *key in @[@"com.apple.containermanager.identifier", @"com.apple.containermanager.identity"]) {
        if (!CCBudget(context, error)) return nil;
        // Darwin's six-argument fgetxattr: fd, name, value, size, position, options.
        // No XATTR_NOFOLLOW is needed: this is an already fixed directory fd.
        ssize_t size = fgetxattr(fd, key.UTF8String, NULL, 0, 0, 0);
        if (size < 0) {
            int code = errno;
            if (code == ENOATTR || code == ENOTSUP) continue;
            CCPOSIX(error, code, [@"Read container xattr size " stringByAppendingString:key]);
            return nil;
        }
        if (size == 0 || size > 65536) {
            CCFail(error, CCDiagnosticReaderErrorIdentity, @"Identity xattr is empty or exceeds 65536 bytes.");
            return nil;
        }
        NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)size];
        ssize_t count = fgetxattr(fd, key.UTF8String, data.mutableBytes, data.length, 0, 0);
        if (count < 0) { CCPOSIX(error, errno, @"Read container identity xattr"); return nil; }
        if (count != size) {
            CCFail(error, CCDiagnosticReaderErrorChanged, @"Identity xattr changed size while reading.");
            return nil;
        }
        NSString *candidate = CCParseXattr(data, error);
        if (!candidate || !CCMergeIdentifier(&identity, candidate, error)) return nil;
    }
    if (!CCBudget(context, error)) return nil;
    int metadata = openat(fd, ".com.apple.mobile_container_manager.metadata.plist", CCFileFlags);
    if (metadata < 0) {
        int code = errno;
        // Only a genuinely absent optional source may be ignored. Denied or
        // malformed sources cannot conceal a contradiction behind another source.
        if (code != ENOENT) { CCPOSIX(error, code, @"Open fixed container metadata"); return nil; }
    } else {
        NSData *data = CCReadRegular(metadata, CCMetadataLimit, NO, context, error);
        close(metadata);
        if (!data) return nil;
        NSError *parseError = nil;
        id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
                                                            format:NULL error:&parseError];
        id candidate = [plist isKindOfClass:[NSDictionary class]] ? plist[@"MCMMetadataIdentifier"] : nil;
        if (![candidate isKindOfClass:[NSString class]] || ![candidate length]) {
            CCFail(error, CCDiagnosticReaderErrorIdentity,
                   @"Metadata plist lacks a readable nonempty MCMMetadataIdentifier string.");
            return nil;
        }
        if (!CCMergeIdentifier(&identity, candidate, error)) return nil;
    }
    if (!identity) {
        CCFail(error, CCDiagnosticReaderErrorIdentity, @"No readable exact container identity is available.");
        return nil;
    }
    if (!CCBudget(context, error) || !CCStat(fd, &after, error)) return nil;
    if (!CCSame(before, after)) {
        CCFail(error, CCDiagnosticReaderErrorChanged, @"Container changed during identity validation.");
        return nil;
    }
    return identity;
}

static BOOL CCVerifyTarget(int fd, uint64_t device, uint64_t inode, CCContext *context, NSError **error)
{
    struct stat info;
    if (!CCStat(fd, &info, error)) return NO;
    if ((uint64_t)info.st_dev != device || (uint64_t)info.st_ino != inode) {
        CCFail(error, CCDiagnosticReaderErrorChanged, @"Container device/inode no longer matches discovery.");
        return NO;
    }
    NSString *identity = CCIdentity(fd, context, error);
    if (!identity) return NO;
    if ([identity isEqualToString:CCTarget]) return YES;
    CCFail(error, CCDiagnosticReaderErrorIdentity, @"Container identifier is not exactly com.apple.CarPlayWallpaper.");
    return NO;
}

static int CCOpenCache(int container, BOOL *missing, CCContext *context, NSError **error)
{
    *missing = NO;
    // Start with a separately owned descriptor; closing it never consumes the
    // caller's container descriptor. All components are compile-time constants.
    int current = CCChildDirectory(container, @"Library", YES, missing, context, error);
    if (current < 0) return -1;
    for (NSString *part in @[@"Caches", @"MappedImageCache", @"com.apple.CarPlayApp.wallpaper-images"]) {
        int next = CCChildDirectory(current, part, YES, missing, context, error);
        close(current);
        if (next < 0) return -1;
        current = next;
    }
    return current;
}

static BOOL CCAllowedFile(NSString *name)
{
    if (![name isKindOfClass:[NSString class]] || !name.length
        || [name containsString:@"/"] || [name containsString:@".."]
        || [name rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location != NSNotFound) return NO;
    // Same pattern as WQWhitelist.isAllowedCacheFile, not CARWallpaper.*.
    // ICU \\d is deliberately retained, including its Unicode decimal digits.
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:
        @"^CARWallpaper[A-Za-z]+-(Dark|Light)(-\\d+)?\\.cpbitmap$" options:0 error:NULL];
    NSRange whole = NSMakeRange(0, name.length);
    NSTextCheckingResult *match = [pattern firstMatchInString:name options:0 range:whole];
    // Require a complete match as a hardening against ICU $ matching before a
    // terminal newline. This never broadens the original whitelist.
    return match && NSEqualRanges(match.range, whole);
}

// fdopendir owns fd on success; on failure POSIX leaves it with the caller.
static DIR *CCStream(int fd, NSError **error)
{
    DIR *stream = fdopendir(fd);
    if (!stream) { int code = errno; close(fd); CCPOSIX(error, code, @"fdopendir diagnostic directory"); }
    return stream;
}

// 1 = entry, 0 = EOF, -1 = error. Count ALL non-dot entries before filtering,
// so a directory full of unrelated names cannot bypass the resource limit.
static int CCNext(DIR *stream, NSUInteger *count, NSString **name, CCContext *context, NSError **error)
{
    for (;;) {
        if (!CCBudget(context, error)) return -1;
        errno = 0;
        struct dirent *entry = readdir(stream);
        if (!entry) {
            int code = errno;
            if (code) { CCPOSIX(error, code, @"readdir diagnostic directory"); return -1; }
            return CCBudget(context, error) ? 0 : -1;
        }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        if (*count >= CCEntryLimit) {
            CCFail(error, CCDiagnosticReaderErrorLimit, @"Directory exceeds 4096 entries; no partial result returned.");
            return -1;
        }
        ++*count;
        *name = [[NSString alloc] initWithUTF8String:entry->d_name];
        return 1;
    }
}

NSDictionary<NSString *, id> *CCDiagnosticCopyContainerIdentity(NSString *path, NSError **error)
{
    CCContext context;
    if (!CCStart(&context, error)) return nil;
    int fd = CCOpenContainer(path, &context, error);
    if (fd < 0) return nil;
    NSString *identity = CCIdentity(fd, &context, error);
    struct stat info;
    BOOL valid = identity && CCStat(fd, &info, error);
    close(fd);
    if (!valid) return nil;
    return @{@"identifier": identity, @"device": @((uint64_t)info.st_dev), @"inode": @((uint64_t)info.st_ino)};
}

NSArray<NSString *> *CCDiagnosticListContainers(NSError **error)
{
    CCContext context;
    if (!CCStart(&context, error)) return nil;
    int fd = CCOpenRoot(&context, error);
    if (fd < 0) return nil;
    struct stat before, after;
    if (!CCStat(fd, &before, error)) { close(fd); return nil; }
    DIR *stream = CCStream(fd, error);
    if (!stream) return nil; // CCStream already closed fd on failure.
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSUInteger count = 0;
    NSString *name = nil;
    int state;
    while ((state = CCNext(stream, &count, &name, &context, error)) > 0) {
        if (!CCUUID(name)) continue;
        struct stat candidate;
        if (fstatat(dirfd(stream), name.fileSystemRepresentation, &candidate, AT_SYMLINK_NOFOLLOW) != 0) {
            CCPOSIX(error, errno, @"Inspect UUID container candidate");
            state = -1; break;
        }
        if (!S_ISDIR(candidate.st_mode)) continue; // Never return a symlink/FIFO candidate.
        [paths addObject:[CCRoot stringByAppendingPathComponent:name]];
    }
    BOOL valid = state == 0 && CCStat(dirfd(stream), &after, error);
    if (valid && !CCSame(before, after)) {
        CCFail(error, CCDiagnosticReaderErrorChanged, @"Application directory changed during enumeration.");
        valid = NO;
    }
    closedir(stream); // Sole owner of fd after fdopendir success.
    if (!valid) return nil;
    return [paths sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSDictionary<NSString *, id> *> *CCDiagnosticListCacheFiles(NSString *container, uint64_t device,
                                                                  uint64_t inode, NSError **error)
{
    CCContext context;
    if (!CCStart(&context, error)) return nil;
    int owner = CCOpenContainer(container, &context, error);
    if (owner < 0) return nil;
    if (!CCVerifyTarget(owner, device, inode, &context, error)) { close(owner); return nil; }
    BOOL missing = NO;
    int cache = CCOpenCache(owner, &missing, &context, error);
    if (cache < 0) {
        BOOL valid = missing && CCVerifyTarget(owner, device, inode, &context, error);
        close(owner);
        return valid ? @[] : nil;
    }
    struct stat before, after;
    if (!CCStat(cache, &before, error)) { close(cache); close(owner); return nil; }
    DIR *stream = CCStream(cache, error);
    if (!stream) { close(owner); return nil; }
    NSMutableArray<NSDictionary<NSString *, id> *> *files = [NSMutableArray array];
    NSUInteger count = 0;
    NSString *name = nil;
    int state;
    while ((state = CCNext(stream, &count, &name, &context, error)) > 0) {
        if (!CCAllowedFile(name)) continue;
        int file = openat(dirfd(stream), name.fileSystemRepresentation, CCFileFlags);
        if (file < 0) { CCPOSIX(error, errno, @"Open cache entry"); state = -1; break; }
        struct stat info;
        BOOL valid = CCStat(file, &info, error);
        close(file);
        if (!valid) { state = -1; break; }
        if (!S_ISREG(info.st_mode) || info.st_size < 0 || info.st_size > CCFileLimit) {
            CCFail(error, CCDiagnosticReaderErrorInvalidFile, @"Matching cache entry is not a regular file of at most 256 MiB.");
            state = -1; break;
        }
        [files addObject:@{@"fileName": name, @"byteCount": @((uint64_t)info.st_size)}];
    }
    BOOL valid = state == 0 && CCStat(dirfd(stream), &after, error);
    if (valid && !CCSame(before, after)) {
        CCFail(error, CCDiagnosticReaderErrorChanged, @"Cache directory changed during enumeration.");
        valid = NO;
    }
    closedir(stream);
    if (valid) valid = CCVerifyTarget(owner, device, inode, &context, error);
    close(owner);
    return valid ? [files copy] : nil;
}

NSData *CCDiagnosticReadCacheFile(NSString *container, uint64_t device, uint64_t inode,
                                 NSString *fileName, NSError **error)
{
    CCContext context;
    if (!CCStart(&context, error)) return nil;
    if (!CCAllowedFile(fileName)) {
        CCFail(error, CCDiagnosticReaderErrorInvalidInput, @"Cache file name is outside the exact wallpaper whitelist.");
        return nil;
    }
    int owner = CCOpenContainer(container, &context, error);
    if (owner < 0) return nil;
    if (!CCVerifyTarget(owner, device, inode, &context, error)) { close(owner); return nil; }
    BOOL missing = NO;
    int cache = CCOpenCache(owner, &missing, &context, error);
    if (cache < 0) {
        if (missing) CCPOSIX(error, ENOENT, @"Fixed cache directory is absent");
        close(owner);
        return nil;
    }
    int fd = openat(cache, fileName.fileSystemRepresentation, CCFileFlags);
    int code = fd < 0 ? errno : 0;
    close(cache);
    if (fd < 0) { close(owner); CCPOSIX(error, code, @"Open whitelisted cache file"); return nil; }
    NSData *data = CCReadRegular(fd, CCFileLimit, NO, &context, error);
    close(fd);
    if (data && !CCVerifyTarget(owner, device, inode, &context, error)) data = nil;
    close(owner);
    return data;
}

NSData *CCDiagnosticReadCarPlayPreferences(NSError **error)
{
    CCContext context;
    if (!CCStart(&context, error) || !CCBudget(&context, error)) return nil;
    int directory = open("/", CCDirectoryFlags);
    if (directory < 0) { CCPOSIX(error, errno, @"Open trusted / root for preferences"); return nil; }
    for (NSString *part in @[@"private", @"var", @"mobile", @"Library", @"Preferences"]) {
        int next = CCChildDirectory(directory, part, NO, NULL, &context, error);
        close(directory);
        if (next < 0) return nil;
        directory = next;
    }
    int fd = openat(directory, "com.apple.carplay.plist", CCFileFlags);
    int code = fd < 0 ? errno : 0;
    close(directory);
    if (fd < 0) { CCPOSIX(error, code, @"Open fixed CarPlay preferences"); return nil; }
    NSData *data = CCReadRegular(fd, 4 * 1024 * 1024, NO, &context, error);
    close(fd);
    return data;
}
