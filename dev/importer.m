#import "importer.h"
#import "localization.h"
#import <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <stdio.h>
#include <unistd.h>

static NSString *const importDomain = @"org.pcnative.pharaoh-import";
static NSString *const markerName = @".pcnative-pharaoh-import";
static NSString *tr(NSString *de, NSString *en) { return PharaohTranslate(de, en); }

static BOOL importError(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:importDomain code:1
                                      userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}

static NSString *fileHash(NSURL *url, NSError **error) {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:url error:error];
    if (!handle) return nil;
    CC_SHA256_CTX hash;
    CC_SHA256_Init(&hash);
    for (;;) {
        @autoreleasepool {
            NSData *data = [handle readDataUpToLength:1024 * 1024 error:error];
            if (!data) { [handle closeFile]; return nil; }
            if (!data.length) break;
            CC_SHA256_Update(&hash, data.bytes, (CC_LONG)data.length);
        }
    }
    [handle closeFile];
    unsigned char result[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(result, &hash);
    NSMutableString *hex = [NSMutableString stringWithCapacity:2 * sizeof(result)];
    for (NSUInteger i = 0; i < sizeof(result); ++i) [hex appendFormat:@"%02x", result[i]];
    return hex;
}

static BOOL regularFile(NSURL *url, unsigned long long bytes) {
    NSDictionary *values = [url resourceValuesForKeys:@[NSURLIsRegularFileKey, NSURLIsSymbolicLinkKey,
                                                        NSURLFileSizeKey] error:NULL];
    return [values[NSURLIsRegularFileKey] boolValue] && ![values[NSURLIsSymbolicLinkKey] boolValue] &&
        [values[NSURLFileSizeKey] unsignedLongLongValue] == bytes;
}

static BOOL matchesFile(NSURL *url, NSDictionary *entry, NSError **error) {
    if (!regularFile(url, [entry[@"size"] unsignedLongLongValue]))
        return importError(error, [NSString stringWithFormat:tr(@"Fehlende oder falsche Datei: %@",
                                                                @"Missing or incorrect file: %@"), entry[@"path"]]);
    NSString *actual = fileHash(url, error);
    if (!actual) return NO;
    if (![actual isEqualToString:entry[@"sha256"]])
        return importError(error, [NSString stringWithFormat:tr(@"Datei stimmt nicht mit der unterstützten Steam-Version überein: %@",
                                                                @"File does not match the supported Steam version: %@"), entry[@"path"]]);
    return YES;
}

static NSDictionary *loadManifest(NSBundle *bundle, NSError **error) {
    NSURL *url = [bundle URLForResource:@"PharaohImport" withExtension:@"json"];
    NSData *encoded = url ? [NSData dataWithContentsOfURL:url options:0 error:error] : nil;
    if (!encoded) { importError(error, tr(@"Importmanifest fehlt.", @"Import manifest is missing.")); return nil; }
    id manifest = [NSJSONSerialization JSONObjectWithData:encoded options:0 error:error];
    return [manifest isKindOfClass:NSDictionary.class] ? manifest : nil;
}

static NSString *marker(NSDictionary *manifest) {
    return [@"PCNative Pharaoh Steam import\n" stringByAppendingString:manifest[@"patched"][@"sha256"]];
}

static BOOL isManaged(NSURL *game) {
    NSString *value = [NSString stringWithContentsOfURL:[game URLByAppendingPathComponent:markerName]
                                               encoding:NSUTF8StringEncoding error:NULL];
    return [value hasPrefix:@"PCNative Pharaoh Steam import\n"];
}

static NSDictionary *installedEntry(NSDictionary *manifest, NSDictionary *entry) {
    return [entry[@"path"] isEqualToString:manifest[@"patched"][@"path"]] ? manifest[@"patched"] : entry;
}

static BOOL isReady(NSURL *game, NSDictionary *manifest) {
    NSString *value = [NSString stringWithContentsOfURL:[game URLByAppendingPathComponent:markerName]
                                               encoding:NSUTF8StringEncoding error:NULL];
    if (![value isEqualToString:marker(manifest)]) return NO;
    for (NSDictionary *original in manifest[@"files"]) {
        NSDictionary *entry = installedEntry(manifest, original);
        NSURL *url = [game URLByAppendingPathComponent:entry[@"path"]];
        if (!regularFile(url, [entry[@"size"] unsignedLongLongValue])) return NO;
        if ([entry[@"critical"] boolValue] && !matchesFile(url, entry, NULL)) return NO;
    }
    NSDictionary *bootstrap = manifest[@"bootstrap"];
    if (bootstrap && !matchesFile([game URLByAppendingPathComponent:bootstrap[@"path"]], bootstrap, NULL)) return NO;
    for (NSString *alias in manifest[@"aliases"]) {
        NSURL *file = [game URLByAppendingPathComponent:alias];
        NSURL *original = [game URLByAppendingPathComponent:manifest[@"aliases"][alias]];
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:original.path error:NULL];
        if (!attributes || !regularFile(file, [attributes fileSize])) return NO;
    }
    return YES;
}

// The catalogue specifies fixed relative paths from the verified Windows release.
// Refuse symlink components so the import only reads files within that directory.
static NSURL *sourceFile(NSURL *root, NSString *relative, NSError **error) {
    NSURL *current = root;
    for (NSString *part in [relative componentsSeparatedByString:@"/"]) {
        current = [current URLByAppendingPathComponent:part];
        NSDictionary *values = [current resourceValuesForKeys:@[NSURLIsSymbolicLinkKey] error:error];
        if (!values || [values[NSURLIsSymbolicLinkKey] boolValue]) {
            importError(error, [NSString stringWithFormat:tr(@"Datei fehlt oder ist ein symbolischer Link: %@",
                                                             @"Missing file or symbolic link: %@"), relative]);
            return nil;
        }
    }
    return current;
}

static BOOL patchAssembly(NSBundle *bundle, NSURL *game, NSDictionary *manifest, NSError **error) {
    NSDictionary *entry = manifest[@"patched"];
    NSURL *original = [game URLByAppendingPathComponent:entry[@"path"]];
    NSURL *patched = [[original URLByDeletingLastPathComponent] URLByAppendingPathComponent:@".native-assembly.tmp"];
    NSURL *patch = [bundle URLForResource:@"PharaohManaged" withExtension:@"bsdiff"];
    if (!patch) return importError(error, tr(@"Kompatibilitätspatch fehlt.", @"Compatibility patch is missing."));
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/bspatch"];
    task.arguments = @[original.path, patched.path, patch.path];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:error]) return NO;
    [task waitUntilExit];
    if (task.terminationStatus || !matchesFile(patched, entry, error))
        return importError(error, tr(@"Der lokale Kompatibilitätspatch ist fehlgeschlagen.", @"Could not apply the local compatibility patch."));
    if (rename(patched.fileSystemRepresentation, original.fileSystemRepresentation) != 0)
        return importError(error, @(strerror(errno)));
    return YES;
}

typedef void (^ImportProgress)(NSUInteger done, NSUInteger total);
static BOOL installGame(NSBundle *bundle, NSURL *state, NSURL *source, NSURL *game,
                        NSDictionary *manifest, ImportProgress progress, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL existing = [fm fileExistsAtPath:game.path];
    if (existing && !isManaged(game))
        return importError(error, tr(@"Ein fremder GameData-Ordner ist bereits vorhanden. Verschiebe ihn vor dem Import.",
                                     @"An existing GameData folder is unmanaged. Move it out of the way before importing."));
    NSURL *stage = [state URLByAppendingPathComponent:[@".pharaoh-import-" stringByAppendingString:NSUUID.UUID.UUIDString]
                                          isDirectory:YES];
    if (![fm createDirectoryAtURL:stage withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    BOOL ok = NO;
    @try {
        NSUInteger done = 0, total = [manifest[@"files"] count] + 1;
        for (NSDictionary *entry in manifest[@"files"]) {
            NSString *relative = entry[@"path"];
            NSURL *input = sourceFile(source, relative, error);
            NSURL *output = [stage URLByAppendingPathComponent:relative];
            if (!input || !regularFile(input, [entry[@"size"] unsignedLongLongValue])) {
                importError(error, [NSString stringWithFormat:tr(@"Fehlende oder falsche Datei: %@", @"Missing or incorrect file: %@"), relative]);
                return NO;
            }
            if (![fm createDirectoryAtURL:output.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error] ||
                ![fm copyItemAtURL:input toURL:output error:error] || !matchesFile(output, entry, error)) return NO;
            progress(++done, total);
        }
        if (!patchAssembly(bundle, stage, manifest, error)) return NO;
        NSDictionary *bootstrap = manifest[@"bootstrap"];
        if (bootstrap) {
            NSString *name = [bootstrap[@"path"] lastPathComponent];
            NSURL *input = [bundle.resourceURL URLByAppendingPathComponent:name];
            NSURL *output = [stage URLByAppendingPathComponent:bootstrap[@"path"]];
            if (![fm copyItemAtURL:input toURL:output error:error] || !matchesFile(output, bootstrap, error)) return NO;
        }
        for (NSString *alias in manifest[@"aliases"]) {
            NSURL *original = [stage URLByAppendingPathComponent:manifest[@"aliases"][alias]];
            NSURL *link = [stage URLByAppendingPathComponent:alias];
            if (![fm linkItemAtURL:original toURL:link error:error]) return NO;
        }
        for (NSString *relative in manifest[@"directories"]) {
            NSURL *previous = [game URLByAppendingPathComponent:relative];
            NSURL *next = [stage URLByAppendingPathComponent:relative];
            if (existing && [fm fileExistsAtPath:previous.path]) {
                if (![fm copyItemAtURL:previous toURL:next error:error]) return NO;
            } else if (![fm createDirectoryAtURL:next withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        }
        if (![marker(manifest) writeToURL:[stage URLByAppendingPathComponent:markerName]
                               atomically:YES encoding:NSUTF8StringEncoding error:error]) return NO;
        if (existing) {
            if (renamex_np(stage.fileSystemRepresentation, game.fileSystemRepresentation, RENAME_SWAP) != 0)
                return importError(error, @(strerror(errno)));
        } else if (![fm moveItemAtURL:stage toURL:game error:error]) return NO;
        progress(total, total);
        ok = YES;
    } @finally {
        [fm removeItemAtURL:stage error:NULL];
    }
    return ok;
}

NSURL *PharaohReadyGame(NSBundle *bundle, NSURL *state) {
    NSDictionary *manifest = loadManifest(bundle, NULL);
    NSURL *game = [state URLByAppendingPathComponent:@"GameData" isDirectory:YES];
    return manifest && isReady(game, manifest) ? game : nil;
}

NSURL *PharaohImportedGame(NSBundle *bundle, NSURL *state, NSURL *source,
                          BOOL interactive, BOOL reimport, NSError **error) {
    NSDictionary *manifest = loadManifest(bundle, error);
    if (!manifest) return nil;
    NSURL *game = [state URLByAppendingPathComponent:@"GameData" isDirectory:YES];
    if (!reimport && !source && isReady(game, manifest)) return game;
    if (!source && !interactive) {
        importError(error, tr(@"Importiere zuerst die Spiel-Dateien mit --import.", @"Import the game files first with --import."));
        return nil;
    }
    if (!source) {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app activate];
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.canChooseDirectories = YES;
        panel.canChooseFiles = NO;
        panel.allowsMultipleSelection = NO;
        panel.prompt = tr(@"Importieren", @"Import");
        panel.message = tr(@"Wähle den Steam-Installationsordner von Pharaoh A New Era (Version 1.5).",
                           @"Select your Pharaoh A New Era Steam installation folder (version 1.5).");
        if ([panel runModal] != NSModalResponseOK) return nil;
        source = panel.URL;
    }
    if (!interactive) return installGame(bundle, state, source, game, manifest, ^(NSUInteger done, NSUInteger total) {
        if (done == total) fprintf(stdout, "Imported %lu files and verified compatibility patch.\n", (unsigned long)(total - 1));
    }, error) ? game : nil;

    NSApplication *app = NSApplication.sharedApplication;
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 390, 105)
                                                styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    panel.title = tr(@"Spieldateien importieren", @"Importing game files");
    NSTextField *label = [NSTextField labelWithString:tr(@"Spieldateien werden geprüft und kopiert …", @"Verifying and copying game files…")];
    label.frame = NSMakeRect(18, 60, 354, 20);
    [panel.contentView addSubview:label];
    NSProgressIndicator *bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(18, 24, 354, 20)];
    bar.indeterminate = NO;
    bar.minValue = 0;
    bar.maxValue = [manifest[@"files"] count] + 1;
    [panel.contentView addSubview:bar];
    [panel center];
    __block BOOL ok = NO;
    __block NSError *operationError = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ok = installGame(bundle, state, source, game, manifest, ^(NSUInteger done, NSUInteger total) {
                dispatch_async(dispatch_get_main_queue(), ^{ bar.doubleValue = done; });
            }, &operationError);
            dispatch_async(dispatch_get_main_queue(), ^{ [app stopModal]; });
        }
    });
    [app runModalForWindow:panel];
    [panel close];
    if (!ok && error) *error = operationError;
    return ok ? game : nil;
}

NSURL *PharaohModsFolder(NSURL *state) {
    return [state URLByAppendingPathComponent:@"Mods" isDirectory:YES];
}

static NSArray<NSString *> *modItems(void) {
    return @[@"BepInEx", @"ModResources", @"ModConfigs.json", @"ModConfigsDefault.json"];
}

// Import only managed BepInEx content and the game's optional mod resources.
// Keep existing local files, including customized plugin configuration.
static BOOL copyModItem(NSURL *source, NSURL *destination, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *properties = [source resourceValuesForKeys:@[NSURLIsSymbolicLinkKey, NSURLIsDirectoryKey,
                                                               NSURLIsRegularFileKey] error:error];
    if (!properties) return NO;
    if ([properties[NSURLIsSymbolicLinkKey] boolValue])
        return importError(error, tr(@"Symbolischer Link im Mod-Paket.", @"Symbolic link in mod package."));
    if ([properties[NSURLIsDirectoryKey] boolValue]) {
        if (![fm createDirectoryAtURL:destination withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        NSArray *children = [fm contentsOfDirectoryAtURL:source includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:error];
        if (!children) return NO;
        for (NSURL *child in children)
            if (!copyModItem(child, [destination URLByAppendingPathComponent:child.lastPathComponent], error)) return NO;
        return YES;
    }
    if (![properties[NSURLIsRegularFileKey] boolValue]) return YES;
    if ([fm fileExistsAtPath:destination.path]) return YES;
    return [fm createDirectoryAtURL:destination.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error] &&
        [fm copyItemAtURL:source toURL:destination error:error];
}

BOOL PharaohModsInstalled(NSURL *state) {
    return [NSFileManager.defaultManager fileExistsAtPath:[PharaohModsFolder(state)
        URLByAppendingPathComponent:@"BepInEx/core/BepInEx.dll"].path];
}

BOOL PharaohImportMods(NSURL *state, NSURL *source, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *destination = PharaohModsFolder(state);
    if (![fm fileExistsAtPath:[source URLByAppendingPathComponent:@"BepInEx/core/BepInEx.dll"].path])
        return importError(error, tr(@"Wähle einen Ordner mit BepInEx 5 (BepInEx/core/BepInEx.dll).",
                                     @"Select a folder containing BepInEx 5 (BepInEx/core/BepInEx.dll)."));
    for (NSString *relative in @[@"BepInEx/core", @"BepInEx/plugins", @"BepInEx/config", @"ModResources",
                                @"ModConfigs.json", @"ModConfigsDefault.json"]) {
        NSURL *input = [source URLByAppendingPathComponent:relative];
        if ([fm fileExistsAtPath:input.path] && !copyModItem(input, [destination URLByAppendingPathComponent:relative], error)) return NO;
    }
    return YES;
}

BOOL PharaohPrepareMods(NSURL *state, NSURL *runtime, BOOL enabled, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (enabled && !PharaohModsInstalled(state))
        return importError(error, tr(@"Importiere zuerst BepInEx 5 und deine Mods.", @"Import BepInEx 5 and your mods first."));
    for (NSString *relative in modItems()) {
        NSURL *input = [PharaohModsFolder(state) URLByAppendingPathComponent:relative];
        NSURL *target = [runtime URLByAppendingPathComponent:relative];
        NSString *old = [fm destinationOfSymbolicLinkAtPath:target.path error:NULL];
        BOOL wanted = enabled && [fm fileExistsAtPath:input.path];
        if (wanted && [old isEqualToString:input.path]) continue;
        if (old && ![fm removeItemAtURL:target error:error]) return NO;
        if (wanted && ![fm createSymbolicLinkAtPath:target.path withDestinationPath:input.path error:error]) return NO;
    }
    return YES;
}
