#include "SZArchiveInternal.h"

@implementation SZArchiveUpdateEncryption

- (instancetype)initWithEncryption:(SZEncryptionMethod)encryption
                          password:(NSString*)password {
    if ((self = [super init])) {
        _encryption = encryption;
        _password = encryption == SZEncryptionMethodNone ? nil : [password copy];
    }
    return self;
}

- (BOOL)validateWithError:(NSError**)error {
    if (_encryption == SZEncryptionMethodNone) {
        return YES;
    }

    NSString* errorKey = nil;
    if (_encryption != SZEncryptionMethodAES256
        && _encryption != SZEncryptionMethodZipCrypto) {
        errorKey = @"app.archive.error.invalidUpdateEncryptionMethod";
    } else if (_password.length == 0) {
        errorKey = @"password.enterPassword";
    } else {
        // Match the ZIP handler's password character range before any writes.
        for (NSUInteger i = 0; i < _password.length; i++) {
            const unichar character = [_password characterAtIndex:i];
            if (character < 0x20 || character > 0x7F) {
                errorKey = @"password.useAscii";
                break;
            }
        }
        if (!errorKey && _encryption == SZEncryptionMethodAES256
            && _password.length > 99) {
            errorKey = @"password.tooLong";
        }
    }

    if (errorKey) {
        if (error) {
            *error = SZMakeError(E_INVALIDARG, SZLocalizedString(errorKey));
        }
        return NO;
    }
    return YES;
}

@end

@implementation SZCompressionSettings
- (id)copyWithZone:(NSZone*)zone {
    SZCompressionSettings* copy = [[[self class] allocWithZone:zone] init];
#define SZ_COPY_SETTING(property) copy.property = self.property
    SZ_COPY_SETTING(format);
    SZ_COPY_SETTING(levelValue);
    SZ_COPY_SETTING(method);
    SZ_COPY_SETTING(updateMode);
    SZ_COPY_SETTING(pathMode);
    SZ_COPY_SETTING(encryption);
    SZ_COPY_SETTING(password);
    SZ_COPY_SETTING(methodName);
    SZ_COPY_SETTING(parameters);
    SZ_COPY_SETTING(memoryUsage);
    SZ_COPY_SETTING(splitVolumes);
    SZ_COPY_SETTING(encryptFileNames);
    SZ_COPY_SETTING(solidMode);
    SZ_COPY_SETTING(dictionarySize);
    SZ_COPY_SETTING(wordSize);
    SZ_COPY_SETTING(numThreads);
    SZ_COPY_SETTING(splitVolumeSize);
    SZ_COPY_SETTING(createSFX);
    SZ_COPY_SETTING(openSharedFiles);
    SZ_COPY_SETTING(deleteAfterCompression);
    SZ_COPY_SETTING(excludeMacResourceFiles);
    SZ_COPY_SETTING(excludeOfficeLockFiles);
    SZ_COPY_SETTING(storeSymbolicLinks);
    SZ_COPY_SETTING(storeHardLinks);
    SZ_COPY_SETTING(storeAlternateDataStreams);
    SZ_COPY_SETTING(storeFileSecurity);
    SZ_COPY_SETTING(preserveSourceAccessTime);
    SZ_COPY_SETTING(storeModificationTime);
    SZ_COPY_SETTING(storeCreationTime);
    SZ_COPY_SETTING(storeAccessTime);
    SZ_COPY_SETTING(setArchiveTimeToLatestFile);
    SZ_COPY_SETTING(timePrecision);
#undef SZ_COPY_SETTING
    return copy;
}

- (instancetype)init {
    if ((self = [super init])) {
        _format = SZArchiveFormat7z;
        _levelValue = 5; // Normal
        _method = SZCompressionMethodLZMA2;
        _encryption = SZEncryptionMethodNone;
        _updateMode = SZCompressionUpdateModeAdd;
        _pathMode = SZCompressionPathModeRelativePaths;
        _methodName = @"LZMA2";
        _solidMode = YES;
        _openSharedFiles = NO;
        _deleteAfterCompression = NO;
        _storeSymbolicLinks = SZCompressionBoolSettingNotDefined;
        _storeHardLinks = SZCompressionBoolSettingNotDefined;
        _storeAlternateDataStreams = SZCompressionBoolSettingNotDefined;
        _storeFileSecurity = SZCompressionBoolSettingNotDefined;
        _preserveSourceAccessTime = SZCompressionBoolSettingNotDefined;
        _storeModificationTime = SZCompressionBoolSettingNotDefined;
        _storeCreationTime = SZCompressionBoolSettingNotDefined;
        _storeAccessTime = SZCompressionBoolSettingNotDefined;
        _setArchiveTimeToLatestFile = SZCompressionBoolSettingNotDefined;
        _timePrecision = SZCompressionTimePrecisionAutomatic;
    }
    return self;
}
@end

@implementation SZExtractionSettings
- (instancetype)init {
    if ((self = [super init])) {
        _pathMode = SZPathModeFullPaths;
        _overwriteMode = SZOverwriteModeAsk;
        _preserveNtSecurityInfo = NO;
    }
    return self;
}
@end

@implementation SZArchiveItemReference

- (instancetype)initWithArchiveIndex:(NSUInteger)archiveIndex
                                path:(NSString*)path
                         isDirectory:(BOOL)isDirectory
                  snapshotIdentifier:(NSUUID*)snapshotIdentifier {
    if ((self = [super init])) {
        _archiveIndex = archiveIndex;
        _path = [path copy];
        _directory = isDirectory;
        _snapshotIdentifier = [snapshotIdentifier copy];
    }
    return self;
}

- (instancetype)initWithLogicalDirectoryPath:(NSString*)path
                          snapshotIdentifier:(NSUUID*)snapshotIdentifier {
    return [self initWithArchiveIndex:NSNotFound
                                 path:path
                          isDirectory:YES
                   snapshotIdentifier:snapshotIdentifier];
}

- (BOOL)hasArchiveIndex {
    return _archiveIndex != NSNotFound;
}

@end

@implementation SZArchiveEntry
- (instancetype)init {
    if ((self = [super init])) {
        _path = @"";
        _pathParts = @[];
        _propertyValues = @{ };
    }
    return self;
}
@end
@implementation SZArchiveEntryProperty
@end
@implementation SZFormatInfo
@end
@implementation SZCompressionResourceInfo
@end
