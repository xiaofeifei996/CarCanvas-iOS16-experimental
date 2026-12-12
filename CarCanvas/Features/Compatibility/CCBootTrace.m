#import "CCBootTrace.h"
#include <sys/stat.h>
#include <sys/file.h>
#include <sys/time.h>
#include <fcntl.h>
#include <unistd.h>
#include <pthread.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <limits.h>

#if CARCANVAS_IOS16_TROLLSTORE
// The normal app never executes this tracer. Pre-prepare records stay in C memory.
static pthread_mutex_t CCTraceLock = PTHREAD_MUTEX_INITIALIZER;
static char CCTraceHome[PATH_MAX];
static int CCTraceContainer = -1;
static int CCTraceReady;
static const char CCTraceName[] = "carcanvas-boot.log";
static const off_t CCTraceLimit = 128 * 1024;
static const size_t CCTraceMetadataLimit = 256 * 1024;
enum { CCTraceQueueCapacity = 32, CCTraceLineCapacity = 192 };
static char CCTracePending[CCTraceQueueCapacity][CCTraceLineCapacity];
static size_t CCTracePendingCount;

static int CCTraceSetHome(const char *home, char canonical[PATH_MAX]) {
    canonical[0] = 0;
    if (!home) return 0;
    const char *base = "/private/var/mobile/Containers/Data/Application/";
    const char *tail = NULL;
    if (strncmp(home, base, strlen(base)) == 0) tail = home + strlen(base);
    else {
        const char *alias = "/var/mobile/Containers/Data/Application/";
        if (strncmp(home, alias, strlen(alias)) == 0) tail = home + strlen(alias);
    }
    if (!tail || strlen(tail) != 36) return 0;
    for (int i = 0; i < 36; ++i) {
        char c = tail[i];
        if (i == 8 || i == 13 || i == 18 || i == 23) { if (c != '-') return 0; }
        else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) return 0;
    }
    int n = snprintf(canonical, PATH_MAX, "%s%s", base, tail);
    return n > 0 && n < PATH_MAX;
}

// Resolve only the canonical container, with no creation or symlink following.
static int CCTraceContainerDirectory(const char *home) {
    char path[PATH_MAX];
    if (snprintf(path, sizeof(path), "%s", home) >= (int)sizeof(path)) return -1;
    int fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    char *save = NULL;
    char *part = strtok_r(path + 1, "/", &save);
    while (part) {
        int next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        close(fd);
        if (next < 0) return -1;
        fd = next;
        part = strtok_r(NULL, "/", &save);
    }
    return fd;
}

// Prepare only: bounded fd read, then Foundation parsing of the fixed metadata.
static int CCTraceMetadataMatches(int container) {
    int fd = openat(container, ".com.apple.mobile_container_manager.metadata.plist",
                    O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1 ||
        st.st_size <= 0 || st.st_size > (off_t)CCTraceMetadataLimit) {
        close(fd); return 0;
    }
    size_t expected = (size_t)st.st_size, done = 0;
    unsigned char *bytes = malloc(expected + 1);
    if (!bytes) { close(fd); return 0; }
    // One extra byte detects growth; short reads, errors and size changes fail closed.
    while (done < expected + 1) {
        ssize_t n = read(fd, bytes + done, expected + 1 - done);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { if (n < 0) done = expected + 1; break; }
        done += (size_t)n;
    }
    int valid = done == expected && fstat(fd, &st) == 0 && S_ISREG(st.st_mode) &&
                st.st_nlink == 1 && st.st_size == (off_t)expected;
    close(fd);
    NSData *data = valid ? [NSData dataWithBytes:bytes length:done] : nil;
    free(bytes);
    if (!data) return 0;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
    if (![plist isKindOfClass:[NSDictionary class]]) return 0;
    id identifier = [(NSDictionary *)plist objectForKey:@"MCMMetadataIdentifier"];
    return [identifier isKindOfClass:[NSString class]] && [identifier isEqualToString:@"com.carcanvas.ios16"];
}

// Use the verified, pinned container fd; create only its fixed Documents child.
static int CCTraceDirectory(int create) {
    if (CCTraceContainer < 0 || !CCTraceHome[0]) return -1;
    int dir = openat(CCTraceContainer, "Documents", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dir < 0 && errno == ENOENT && create) {
        if (mkdirat(CCTraceContainer, "Documents", 0700) == 0 || errno == EEXIST)
            dir = openat(CCTraceContainer, "Documents", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    }
    return dir;
}

static int CCTraceOpen(int writing) {
    int dir = CCTraceDirectory(writing);
    if (dir < 0) return -1;
    int flags = (writing ? O_WRONLY | O_APPEND | O_CREAT : O_RDONLY) | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC;
    int fd = openat(dir, CCTraceName, flags, 0600);
    close(dir);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size < 0 || st.st_size > CCTraceLimit) {
        close(fd); return -1;
    }
    if (writing && fchmod(fd, 0600) != 0) { close(fd); return -1; }
    return fd;
}

// Caller holds CCTraceLock; never called before container identity verification.
static int CCTraceWrite(const char *line) {
    int fd = CCTraceOpen(1), success = 0;
    if (fd < 0) return 0;
    // Only the advisory lock is nonblocking; ordinary I/O and fsync can still stall.
    if (flock(fd, LOCK_EX | LOCK_NB) == 0) {
        struct stat st;
        int n = (int)strlen(line);
        if (n > 0 && n < CCTraceLineCapacity && fstat(fd, &st) == 0 &&
            S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_size >= 0 && st.st_size <= CCTraceLimit) {
            if (st.st_size + n > CCTraceLimit && ftruncate(fd, 0) != 0) n = 0;
            size_t done = 0;
            while (n > 0 && done < (size_t)n) {
                ssize_t w = write(fd, line + done, (size_t)n - done);
                if (w < 0 && errno == EINTR) continue;
                if (w <= 0) break;
                done += (size_t)w;
            }
            // fsync attempts persistence, not a power-loss guarantee.
            success = n > 0 && done == (size_t)n && fsync(fd) == 0;
        }
        flock(fd, LOCK_UN);
    }
    close(fd);
    return success;
}

// Fixed C storage only; keep the earliest 32 records and drop new ones when full.
static void CCTraceEnqueue(const char *line) {
    if (CCTracePendingCount < CCTraceQueueCapacity) {
        size_t length = strlen(line) + 1;
        if (length <= CCTraceLineCapacity)
            memcpy(CCTracePending[CCTracePendingCount++], line, length);
    }
}

static void CCTraceFlush(void) {
    CCTraceReady = 0;
    if (CCTraceContainer < 0) return;
    size_t sent = 0;
    while (sent < CCTracePendingCount && CCTraceWrite(CCTracePending[sent])) ++sent;
    CCTraceReady = CCTracePendingCount > 0 && sent == CCTracePendingCount;
    CCTracePendingCount -= sent;
    memmove(CCTracePending, CCTracePending + sent, CCTracePendingCount * CCTraceLineCapacity);
}

void CCBootTraceMark(const char *stage) {
    // Clamp and sanitize fixed stage labels; never log paths or error payloads.
    char label[97]; size_t length = 0;
    if (!stage) stage = "unknown";
    while (length < sizeof(label) - 1 && stage[length]) {
        unsigned char c = (unsigned char)stage[length];
        label[length++] = (c >= 32 && c <= 126) ? (char)c : '_';
    }
    label[length] = 0;
    struct timeval tv; gettimeofday(&tv, NULL);
    char line[CCTraceLineCapacity];
    int n = snprintf(line, sizeof(line), "%lld.%03d pid=%d stage=%s\n", (long long)tv.tv_sec, (int)(tv.tv_usec/1000), getpid(), label);
    if (n <= 0 || n >= (int)sizeof(line)) return;
    pthread_mutex_lock(&CCTraceLock);
    CCTraceEnqueue(line);
    // No disk access (or Foundation) before Prepare has verified the container.
    if (CCTraceContainer < 0) {
        CCTraceReady = 0;
        pthread_mutex_unlock(&CCTraceLock);
        return;
    }
    CCTraceFlush();
    pthread_mutex_unlock(&CCTraceLock);
}

__attribute__((constructor)) static void CCTraceEarliest(void) {
    CCBootTraceMark("c_constructor_entered");
}

void CCBootTracePrepare(void) {
    pthread_mutex_lock(&CCTraceLock);
    // Re-prepare must revoke old authority before any new validation can fail.
    CCTraceReady = 0;
    CCTraceHome[0] = 0;
    if (CCTraceContainer >= 0) close(CCTraceContainer);
    CCTraceContainer = -1;
    char canonical[PATH_MAX];
    int container = -1;
    if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.carcanvas.ios16"] &&
        CCTraceSetHome(NSHomeDirectory().fileSystemRepresentation, canonical)) {
        container = CCTraceContainerDirectory(canonical);
        if (container >= 0 && CCTraceMetadataMatches(container)) {
            memcpy(CCTraceHome, canonical, strlen(canonical) + 1);
            CCTraceContainer = container;
            container = -1;
            CCTraceEnqueue("stage=trace_prepare_completed\n");
            CCTraceFlush();
        }
    }
    if (container >= 0) close(container);
    pthread_mutex_unlock(&CCTraceLock);
}
int CCBootTraceIsReady(void) {
    pthread_mutex_lock(&CCTraceLock); int ready = CCTraceReady; pthread_mutex_unlock(&CCTraceLock); return ready;
}
NSString *CCBootTracePath(void) {
    pthread_mutex_lock(&CCTraceLock);
    NSString *path = (CCTraceContainer >= 0 && CCTraceHome[0]) ? [NSString stringWithFormat:@"%s/Documents/%s", CCTraceHome, CCTraceName] : @"";
    pthread_mutex_unlock(&CCTraceLock); return path;
}
NSString *CCBootTraceSnapshot(void) {
    pthread_mutex_lock(&CCTraceLock);
    int fd = CCTraceOpen(0);
    NSMutableData *data = [NSMutableData data];
    if (fd >= 0) {
        char buffer[2048]; ssize_t n; size_t remaining = (size_t)CCTraceLimit;
        while (remaining && (n = read(fd, buffer, MIN(sizeof(buffer), remaining))) > 0) {
            [data appendBytes:buffer length:(NSUInteger)n]; remaining -= (size_t)n;
        }
        close(fd);
    }
    pthread_mutex_unlock(&CCTraceLock);
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}
#else
void CCBootTracePrepare(void) {}
void CCBootTraceMark(const char *stage) { (void)stage; }
int CCBootTraceIsReady(void) { return 0; }
NSString *CCBootTracePath(void) { return @""; }
NSString *CCBootTraceSnapshot(void) { return @""; }
#endif
