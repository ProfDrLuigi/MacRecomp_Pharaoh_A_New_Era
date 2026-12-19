#import <AppKit/AppKit.h>

// The caller holds the same state lock used by the game process.
NSURL *PharaohReadyGame(NSBundle *bundle, NSURL *state);
NSURL *PharaohImportedGame(NSBundle *bundle, NSURL *state, NSURL *source,
                          BOOL interactive, BOOL reimport, NSError **error);

NSURL *PharaohModsFolder(NSURL *state);
BOOL PharaohImportMods(NSURL *state, NSURL *source, NSError **error);
BOOL PharaohModsInstalled(NSURL *state);
BOOL PharaohPrepareMods(NSURL *state, NSURL *runtime, BOOL enabled, NSError **error);
