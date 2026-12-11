// SPDX-License-Identifier: GPL-3.0-or-later
// CarCanvas. Existing project and third-party copyright notices are unchanged.
#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const CCDiagnosticReaderErrorDomain;
typedef NS_ERROR_ENUM(CCDiagnosticReaderErrorDomain, CCDiagnosticReaderError) {
    CCDiagnosticReaderErrorInvalidInput = 1,
    CCDiagnosticReaderErrorIdentity,
    CCDiagnosticReaderErrorInvalidFile,
    CCDiagnosticReaderErrorChanged,
    CCDiagnosticReaderErrorLimit,
    CCDiagnosticReaderErrorTimeout,
};

// C APIs intentionally retain explicit NSError** parameters in Swift (not throws).
// Success clears *error; failure returns nil and supplies an NSError when requested.
// Only direct Application/<UUID> children are accepted, with optional trailing '/'.
// /var is an input alias only; all filesystem traversal uses /private/var.
// Identity dictionary: identifier: NSString, device/inode: NSNumber (uint64).
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable
CCDiagnosticCopyContainerIdentity(NSString *path, NSError * _Nullable * _Nullable error)
    __attribute__((swift_error(none)))
    NS_SWIFT_NAME(CCDiagnosticCopyContainerIdentity(_:error:));

// Candidate discovery only, NOT proof of identity. Returns canonical /private/var paths.
// Both enumeration APIs fail rather than return partial results on limits/errors.
FOUNDATION_EXPORT NSArray<NSString *> * _Nullable
CCDiagnosticListContainers(NSError * _Nullable * _Nullable error)
    __attribute__((swift_error(none)))
    NS_SWIFT_NAME(CCDiagnosticListContainers(error:));

// Every operation reopens the container safely and checks its exact CarPlay identity
// and supplied device/inode. Missing fixed cache directories alone return [].
// Row dictionary: fileName: NSString, byteCount: NSNumber (uint64). Empty regular
// files are listed with byteCount == 0, but ReadCacheFile refuses to decode/read them.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
CCDiagnosticListCacheFiles(NSString *container, uint64_t device, uint64_t inode,
                          NSError * _Nullable * _Nullable error)
    __attribute__((swift_error(none)))
    NS_SWIFT_NAME(CCDiagnosticListCacheFiles(_:device:inode:error:));

// Returns an in-memory copy from the validated descriptor, never a system pathname.
// The caller may decode a private temporary copy; do not reopen the source path.
FOUNDATION_EXPORT NSData * _Nullable
CCDiagnosticReadCacheFile(NSString *container, uint64_t device, uint64_t inode,
                          NSString *fileName, NSError * _Nullable * _Nullable error)
    __attribute__((swift_error(none)))
    NS_SWIFT_NAME(CCDiagnosticReadCacheFile(_:device:inode:fileName:error:));

// Exactly one read-only preference file, reached from / through fixed directory fds.
// Nonempty regular file <= 4 MiB; a missing, denied or changed file is an error.
FOUNDATION_EXPORT NSData * _Nullable
CCDiagnosticReadCarPlayPreferences(NSError * _Nullable * _Nullable error)
    __attribute__((swift_error(none)))
    NS_SWIFT_NAME(CCDiagnosticReadCarPlayPreferences(error:));

NS_ASSUME_NONNULL_END
