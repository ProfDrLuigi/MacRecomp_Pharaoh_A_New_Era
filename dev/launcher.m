#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <fcntl.h>
#include <limits.h>
#include <sys/file.h>
#include <unistd.h>
#if PHARAOH_WRAPPER
#import "importer.h"
#import "localization.h"
#import <QuartzCore/QuartzCore.h>
#endif

static NSString *const gameName = @"Pharaoh A New Era";
static NSString *const guestName = @"Pharaoh.exe";
static BOOL german;

static NSString *localized(NSString *de, NSString *en) {
#if PHARAOH_WRAPPER
    return PharaohTranslate(de, en);
#else
    return german ? de : en;
#endif
}

static int fail(NSString *message, BOOL interactive) {
    fprintf(stderr, "%s: %s\n", gameName.UTF8String, message.UTF8String);
    if (interactive) {
        NSAlert *alert = [NSAlert new];
        alert.alertStyle = NSAlertStyleCritical;
        alert.messageText = gameName;
        alert.informativeText = message;
        [alert runModal];
    }
    return 2;
}

static BOOL parseResolution(NSString *value, NSSize *resolution) {
    int width, height;
    char trailing;
    if (![value isKindOfClass:NSString.class] ||
        sscanf(value.UTF8String, "%dx%d%c", &width, &height, &trailing) != 2 ||
        width < 640 || height < 480 || width > 16384 || height > 16384)
        return NO;
    *resolution = NSMakeSize(width, height);
    return YES;
}

static NSString *resolutionTitle(NSSize size) {
    return [NSString stringWithFormat:@"%.0f × %.0f", size.width, size.height];
}

static NSNumber *parseUpscale(NSString *value) {
    if ([value isEqualToString:@"off"]) return @1.0;
    if ([value isEqualToString:@"1.5"]) return @1.5;
    if ([value isEqualToString:@"2"]) return @2.0;
    return nil;
}

static NSSize upscaledResolution(NSSize renderSize, double scale) {
    // DXMT truncates the scaled dimensions to unsigned integer pixels.
    return NSMakeSize((NSUInteger)(renderSize.width * scale), (NSUInteger)(renderSize.height * scale));
}

static BOOL upscaleFits(NSSize renderSize, double scale) {
    NSSize output = upscaledResolution(renderSize, scale);
    return output.width <= 16384 && output.height <= 16384;
}

static NSDictionary<NSString *, NSString *> *upscaleEnvironment(double scale) {
    if (scale == 1.5 || scale == 2.0) {
        NSString *factor = scale == 1.5 ? @"1.5" : @"2.0";
        return @{@"DXMT_METALFX_SPATIAL_SWAPCHAIN": @"1",
                 @"DXMT_CONFIG": [@"d3d11.metalSpatialUpscaleFactor = " stringByAppendingString:factor]};
    }
    return @{};
}

static NSArray<NSValue *> *availableResolutions(NSSize selectedSize) {
    NSMutableSet<NSValue *> *sizes = [NSMutableSet set];
    // The guest uses a virtual render resolution and can scale to the host
    // window without selecting a hardware display mode.
    const NSSize common[] = {
        {640, 480}, {800, 600}, {960, 540}, {1024, 768},
        {1280, 720}, {1280, 800}, {1280, 960}, {1366, 768}, {1440, 900},
        {1600, 900}, {1680, 1050}, {1920, 1080}, {1920, 1200},
        {2560, 1440}, {2560, 1600}, {3200, 1800}, {3840, 2160}
    };
    for (NSUInteger i = 0; i < sizeof(common) / sizeof(common[0]); ++i)
        [sizes addObject:[NSValue valueWithSize:common[i]]];
    [sizes addObject:[NSValue valueWithSize:selectedSize]];
    NSDictionary *options = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(CGMainDisplayID(),
                                                                  (__bridge CFDictionaryRef)options));
    for (id modeObject in modes) {
        CGDisplayModeRef mode = (__bridge CGDisplayModeRef)modeObject;
        NSSize dimension = NSMakeSize(CGDisplayModeGetWidth(mode), CGDisplayModeGetHeight(mode));
        if (dimension.width >= 640 && dimension.height >= 480 &&
            dimension.width <= 16384 && dimension.height <= 16384)
            [sizes addObject:[NSValue valueWithSize:dimension]];
        dimension = NSMakeSize(CGDisplayModeGetPixelWidth(mode), CGDisplayModeGetPixelHeight(mode));
        if (dimension.width >= 640 && dimension.height >= 480 &&
            dimension.width <= 16384 && dimension.height <= 16384)
            [sizes addObject:[NSValue valueWithSize:dimension]];
    }
    return [[sizes allObjects] sortedArrayUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
        NSSize first = a.sizeValue, second = b.sizeValue;
        double firstArea = first.width * first.height, secondArea = second.width * second.height;
        if (firstArea == secondArea)
            return [@(first.width) compare:@(second.width)];
        return firstArea < secondArea ? NSOrderedAscending : NSOrderedDescending;
    }];
}

static NSString *guestDisplayModes(NSArray<NSValue *> *resolutions, double upscale) {
    NSMutableArray<NSString *> *modes = [NSMutableArray arrayWithCapacity:resolutions.count];
    for (NSValue *value in resolutions) {
        NSSize size = value.sizeValue;
        if (upscaleFits(size, upscale))
            [modes addObject:[NSString stringWithFormat:@"%.0fx%.0f", size.width, size.height]];
    }
    return [modes componentsJoinedByString:@","];
}

static NSTextField *label(NSString *title, NSView *view, NSRect bounds) {
    NSTextField *field = [NSTextField labelWithString:title];
    field.frame = bounds;
    [view addSubview:field];
    return field;
}

@interface PharaohDisplaySelection : NSObject
@property(nonatomic, strong) NSPopUpButton *resolution;
@property(nonatomic, strong) NSPopUpButton *upscale;
@property(nonatomic, strong) NSTextField *output;
- (void)updateOutput:(id)sender;
@end

@implementation PharaohDisplaySelection
- (void)updateOutput:(id)sender {
    (void)sender;
    NSSize size = [self.resolution.selectedItem.representedObject sizeValue];
    for (NSMenuItem *item in self.upscale.itemArray)
        item.enabled = upscaleFits(size, [item.representedObject doubleValue]);
    if (!self.upscale.selectedItem.enabled) [self.upscale selectItemAtIndex:0];
    double scale = [self.upscale.selectedItem.representedObject doubleValue];
    self.output.stringValue = [localized(@"Ausgabeauflösung ", @"Output resolution ")
        stringByAppendingString:resolutionTitle(upscaledResolution(size, scale))];
}
@end

#if PHARAOH_WRAPPER
static NSColor *pharaohColor(CGFloat r, CGFloat g, CGFloat b) {
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
}
static NSColor *pharaohAccent(void) { return pharaohColor(0.35, 0.66, 0.96); }
static NSView *pharaohPanel(NSRect frame, NSColor *color, CGFloat radius) {
    NSView *view = [[NSView alloc] initWithFrame:frame];
    view.wantsLayer = YES;
    view.layer.backgroundColor = color.CGColor;
    view.layer.cornerRadius = radius;
    return view;
}
static NSTextField *pharaohText(NSString *text, NSView *parent, NSRect bounds,
                                 CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *field = label(text, parent, bounds);
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.textColor = color;
    return field;
}
static NSView *pharaohCard(NSView *parent, NSRect frame) {
    NSView *card = pharaohPanel(frame, pharaohColor(0.09, 0.13, 0.19), 12);
    card.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.11].CGColor;
    card.layer.borderWidth = 1;
    [parent addSubview:card];
    return card;
}
static void pharaohDivider(NSView *parent, CGFloat y) {
    [parent addSubview:pharaohPanel(NSMakeRect(20, y, parent.frame.size.width - 40, 1),
                                   [NSColor colorWithWhite:1 alpha:0.10], 0)];
}
static NSButton *pharaohButton(NSString *title, id target, SEL action, NSView *parent, NSRect frame) {
    NSButton *button = [NSButton buttonWithTitle:title target:target action:action];
    button.frame = frame;
    button.controlSize = NSControlSizeLarge;
    button.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    [parent addSubview:button];
    return button;
}

@interface PharaohWrapperController : NSObject <NSWindowDelegate>
@property(nonatomic, strong) NSBundle *bundle;
@property(nonatomic, strong) NSURL *state;
@property(nonatomic, strong) NSURL *game;
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSTextField *heading;
@property(nonatomic, strong) NSArray<NSString *> *titles;
@property(nonatomic, strong) NSArray<NSView *> *pages;
@property(nonatomic, strong) NSArray<NSButton *> *navigation;
@property(nonatomic, strong) NSPopUpButton *presentation;
@property(nonatomic, strong) PharaohDisplaySelection *display;
@property(nonatomic, strong) NSSwitch *hud;
@property(nonatomic, strong) NSSwitch *mods;
@property(nonatomic, strong) NSTextField *modStatus;
@property(nonatomic, strong) NSTextField *gameStatus;
@property(nonatomic, strong) NSButton *openGame;
@property(nonatomic, strong) NSButton *play;
- (void)selectPage:(NSButton *)sender;
- (void)refresh;
- (void)chooseGame:(id)sender;
- (void)openGameFolder:(id)sender;
- (void)importMods:(id)sender;
- (void)openMods:(id)sender;
- (void)start:(id)sender;
- (void)quit:(id)sender;
@end
@implementation PharaohWrapperController
- (void)selectPage:(NSButton *)sender {
    NSInteger index = sender.tag;
    self.heading.stringValue = self.titles[index];
    for (NSUInteger i = 0; i < self.pages.count; ++i) {
        self.pages[i].hidden = i != index;
        NSButton *button = self.navigation[i];
        button.layer.backgroundColor = i == index ? [pharaohAccent() colorWithAlphaComponent:0.17].CGColor : NSColor.clearColor.CGColor;
        button.contentTintColor = i == index ? pharaohAccent() : [NSColor colorWithWhite:1 alpha:0.82];
    }
}
- (void)refresh {
    BOOL installed = PharaohModsInstalled(self.state);
    self.mods.enabled = installed;
    if (!installed) self.mods.state = NSControlStateValueOff;
    self.modStatus.stringValue = installed ? localized(@"BepInEx ist installiert.", @"BepInEx is installed.") :
        localized(@"Importiere BepInEx 5, um Mods zu aktivieren.", @"Import BepInEx 5 to enable managed mods.");
    self.gameStatus.stringValue = self.game ? localized(@"Bereit zum Spielen", @"Ready to play") :
        localized(@"Importiere deine originale Steam-Installation der Version 1.5.", @"Import your original Steam installation of version 1.5.");
    self.gameStatus.textColor = self.game ? pharaohAccent() : NSColor.secondaryLabelColor;
    self.openGame.enabled = self.game != nil;
    self.play.enabled = self.game != nil;
}
- (void)chooseGame:(id)sender {
    NSError *error = nil;
    NSURL *game = PharaohImportedGame(self.bundle, self.state, nil, YES, YES, &error);
    if (game) self.game = game;
    else if (error) fail(error.localizedDescription, YES);
    [self refresh];
}
- (void)openGameFolder:(id)sender { if (self.game) [NSWorkspace.sharedWorkspace openURL:self.game]; }
- (void)importMods:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES; panel.canChooseFiles = NO; panel.allowsMultipleSelection = NO;
    panel.prompt = localized(@"Mods importieren", @"Import Mods");
    panel.message = localized(@"Wähle den Ordner mit BepInEx und ModResources.", @"Select the folder containing BepInEx and ModResources.");
    if ([panel runModal] != NSModalResponseOK) return;
    NSError *error = nil;
    if (!PharaohImportMods(self.state, panel.URL, &error)) { fail(error.localizedDescription, YES); return; }
    [self refresh]; self.mods.state = NSControlStateValueOn;
}
- (void)openMods:(id)sender {
    NSURL *folder = PharaohModsFolder(self.state);
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:&error]) {
        fail(error.localizedDescription, YES); return;
    }
    [NSWorkspace.sharedWorkspace openURL:folder];
}
- (void)start:(id)sender { if (self.game) [NSApp stopModalWithCode:NSModalResponseOK]; }
- (void)quit:(id)sender { [NSApp stopModalWithCode:NSModalResponseCancel]; }
- (BOOL)windowShouldClose:(NSWindow *)sender { [self quit:nil]; return YES; }
@end

static BOOL showWrapperLauncher(NSBundle *bundle, NSArray<NSValue *> *resolutions, NSSize *size,
                                double *upscale, BOOL *fullscreen, BOOL *hud, BOOL fixedHUD,
                                NSURL *state, NSURL **game, BOOL *mods) {
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    PharaohWrapperController *controller = [PharaohWrapperController new];
    controller.bundle = bundle; controller.state = state; controller.game = *game;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 870, 600)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    window.title = gameName;
    window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    window.releasedWhenClosed = NO;
    window.delegate = controller; controller.window = window;
    NSView *root = pharaohPanel(NSMakeRect(0, 0, 870, 600), pharaohColor(0.055, 0.079, 0.116), 0);
    window.contentView = root;
    NSView *sidebar = pharaohPanel(NSMakeRect(0, 0, 210, 600), pharaohColor(0.07, 0.13, 0.22), 0);
    CAGradientLayer *gradient = [CAGradientLayer layer];
    gradient.frame = sidebar.bounds;
    gradient.colors = @[(id)pharaohColor(0.10, 0.20, 0.34).CGColor, (id)pharaohColor(0.06, 0.11, 0.19).CGColor];
    gradient.startPoint = CGPointMake(0, 1); gradient.endPoint = CGPointMake(1, 0);
    [sidebar.layer insertSublayer:gradient atIndex:0];
    [root addSubview:sidebar];
    [root addSubview:pharaohPanel(NSMakeRect(209,0,1,600), [NSColor colorWithWhite:1 alpha:0.10], 0)];
    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(22, 510, 62, 62)];
    icon.image = app.applicationIconImage; icon.imageScaling = NSImageScaleProportionallyUpOrDown; [sidebar addSubview:icon];
    pharaohText(@"Pharaoh", sidebar, NSMakeRect(22, 465, 175, 30), 25, NSFontWeightSemibold, NSColor.whiteColor);
    pharaohText(@"A New Era", sidebar, NSMakeRect(22, 432, 175, 28), 21, NSFontWeightLight, pharaohAccent());
    controller.titles = @[localized(@"Spiel", @"Game"), localized(@"Mods", @"Mods"), localized(@"Spieldateien", @"Game files")];
    NSArray *symbols = @[@"gamecontroller", @"puzzlepiece.extension", @"folder"];
    NSMutableArray *navigation = [NSMutableArray array];
    NSMutableArray *pages = [NSMutableArray array];
    for (NSInteger i = 0; i < controller.titles.count; ++i) {
        NSButton *button = pharaohButton(controller.titles[i], controller, @selector(selectPage:), sidebar,
                                         NSMakeRect(18, 372 - i*48, 174, 42));
        button.bordered = NO; button.alignment = NSTextAlignmentLeft; button.wantsLayer = YES;
        button.layer.cornerRadius = 8; button.tag = i;
        button.image = [NSImage imageWithSystemSymbolName:symbols[i] accessibilityDescription:nil];
        button.imagePosition = NSImageLeft; [navigation addObject:button];
        NSView *page = [[NSView alloc] initWithFrame:NSMakeRect(238, 92, 604, 446)];
        [root addSubview:page]; [pages addObject:page];
    }
    controller.navigation = navigation; controller.pages = pages;
    NSString *gameVersion = [bundle objectForInfoDictionaryKey:@"PCNativeGameVersion"];
    NSString *appVersion = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSColor *mutedColor = [NSColor colorWithWhite:0.70 alpha:1];
    pharaohText(localized(@"Spielversion ", @"Game version "), sidebar, NSMakeRect(22, 63, 180, 16), 11, NSFontWeightMedium, mutedColor);
    pharaohText(gameVersion, sidebar, NSMakeRect(22, 44, 180, 16), 11, NSFontWeightMedium, mutedColor);
    pharaohText([localized(@"App-Version ", @"App version ") stringByAppendingString:appVersion], sidebar, NSMakeRect(22, 24, 180, 16), 11, NSFontWeightMedium, mutedColor);
    controller.heading = pharaohText(@"", root, NSMakeRect(238, 549, 604, 36), 28, NSFontWeightSemibold, NSColor.whiteColor);

    NSView *displayCard = pharaohCard(pages[0], NSMakeRect(0, 60, 604, 386));
    pharaohText(localized(@"Anzeige", @"Display"), displayCard, NSMakeRect(22, 343, 560, 24), 17, NSFontWeightSemibold, pharaohAccent());
    pharaohText(localized(@"Darstellung", @"Display mode"), displayCard, NSMakeRect(22, 293, 330, 24), 14, NSFontWeightMedium, NSColor.whiteColor);
    controller.presentation = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(361, 289, 220, 30) pullsDown:NO];
    [controller.presentation addItemsWithTitles:@[localized(@"Fenster", @"Window"), localized(@"Vollbild", @"Fullscreen")]];
    [controller.presentation selectItemAtIndex:*fullscreen ? 1 : 0]; [displayCard addSubview:controller.presentation];
    pharaohDivider(displayCard, 268);
    pharaohText(localized(@"Renderauflösung", @"Render resolution"), displayCard, NSMakeRect(22, 231, 330, 24), 14, NSFontWeightMedium, NSColor.whiteColor);
    NSPopUpButton *resolution = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(361, 226, 220, 30) pullsDown:NO];
    NSMenuItem *selection = nil;
    for (NSValue *value in resolutions) {
        [resolution addItemWithTitle:resolutionTitle(value.sizeValue)]; resolution.lastItem.representedObject = value;
        if (NSEqualSizes(value.sizeValue, *size)) selection = resolution.lastItem;
    }
    [resolution selectItem:selection]; [displayCard addSubview:resolution]; pharaohDivider(displayCard, 207);
    pharaohText(@"MetalFX", displayCard, NSMakeRect(22, 170, 330, 24), 14, NSFontWeightMedium, NSColor.whiteColor);
    NSPopUpButton *scaler = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(361, 165, 220, 30) pullsDown:NO];
    scaler.autoenablesItems = NO;
    [scaler addItemsWithTitles:@[localized(@"Aus", @"Off"), localized(@"1,5 ×", @"1.5 ×"), @"2 ×"]];
    scaler.itemArray[0].representedObject = @1.0; scaler.itemArray[1].representedObject = @1.5; scaler.itemArray[2].representedObject = @2.0;
    [scaler selectItemAtIndex:*upscale == 2.0 ? 2 : *upscale == 1.5 ? 1 : 0]; [displayCard addSubview:scaler];
    NSTextField *output = pharaohText(@"", displayCard, NSMakeRect(22, 122, 559, 24), 13, NSFontWeightRegular, mutedColor);
    controller.display = [PharaohDisplaySelection new]; controller.display.resolution = resolution; controller.display.upscale = scaler; controller.display.output = output;
    resolution.target = controller.display; resolution.action = @selector(updateOutput:); scaler.target = controller.display; scaler.action = @selector(updateOutput:);
    [controller.display updateOutput:nil]; pharaohDivider(displayCard, 101);
    pharaohText(localized(@"Metal-HUD anzeigen", @"Show Metal HUD"), displayCard, NSMakeRect(22, 48, 400, 24), 14, NSFontWeightMedium, NSColor.whiteColor);
    controller.hud = [[NSSwitch alloc] initWithFrame:NSMakeRect(535, 44, 48, 30)];
    controller.hud.state = *hud ? NSControlStateValueOn : NSControlStateValueOff; controller.hud.enabled = !fixedHUD; [displayCard addSubview:controller.hud];

    NSView *modsCard = pharaohCard(pages[1], NSMakeRect(0, 220, 604, 226));
    pharaohText(@"BepInEx 5", modsCard, NSMakeRect(22, 183, 559, 25), 17, NSFontWeightSemibold, pharaohAccent());
    pharaohText(localized(@"BepInEx-Mods aktivieren (experimentell)", @"Enable BepInEx mods (experimental)"), modsCard,
                NSMakeRect(22, 129, 505, 28), 14, NSFontWeightMedium, NSColor.whiteColor);
    controller.mods = [[NSSwitch alloc] initWithFrame:NSMakeRect(535, 126, 48, 30)];
    controller.mods.state = *mods ? NSControlStateValueOn : NSControlStateValueOff; [modsCard addSubview:controller.mods];
    controller.modStatus = pharaohText(@"", modsCard, NSMakeRect(22, 89, 559, 22), 13, NSFontWeightRegular, mutedColor);
    pharaohDivider(modsCard, 73);
    pharaohButton(localized(@"Mods importieren…", @"Import Mods…"), controller, @selector(importMods:), modsCard, NSMakeRect(22, 21, 264, 34));
    pharaohButton(localized(@"Mod-Ordner öffnen", @"Open Mods Folder"), controller, @selector(openMods:), modsCard, NSMakeRect(308, 21, 274, 34));

    NSView *filesCard = pharaohCard(pages[2], NSMakeRect(0, 220, 604, 226));
    pharaohText(localized(@"Spieldateien", @"Game files"), filesCard, NSMakeRect(22, 183, 559, 25), 17, NSFontWeightSemibold, pharaohAccent());
    controller.gameStatus = pharaohText(@"", filesCard, NSMakeRect(22, 112, 559, 56), 14, NSFontWeightRegular, mutedColor);
    controller.gameStatus.maximumNumberOfLines = 2;
    controller.gameStatus.lineBreakMode = NSLineBreakByWordWrapping;
    pharaohDivider(filesCard, 73);
    pharaohButton(localized(@"Spieldateien importieren…", @"Import game files…"), controller, @selector(chooseGame:), filesCard, NSMakeRect(22, 21, 264, 34));
    controller.openGame = pharaohButton(localized(@"Spielordner öffnen", @"Open game folder"), controller, @selector(openGameFolder:), filesCard, NSMakeRect(308, 21, 274, 34));

    [root addSubview:pharaohPanel(NSMakeRect(238, 77, 604, 1), [NSColor colorWithWhite:1 alpha:0.10], 0)];
    NSButton *quit = pharaohButton(localized(@"Beenden", @"Quit"), controller, @selector(quit:), root, NSMakeRect(581, 21, 119, 38));
    quit.keyEquivalent = @"\033";
    controller.play = pharaohButton(localized(@"Starten", @"Play"), controller, @selector(start:), root, NSMakeRect(712, 21, 130, 38));
    controller.play.bezelColor = pharaohColor(0.13, 0.38, 0.66); controller.play.keyEquivalent = @"\r";
    [controller refresh]; [controller selectPage:controller.navigation[controller.game ? 0 : 2]];
    [window center]; [window makeKeyAndOrderFront:nil]; [app activate];
    NSModalResponse response = [app runModalForWindow:window]; [window orderOut:nil];
    if (response != NSModalResponseOK) return NO;
    [controller.display updateOutput:nil];
    *size = [resolution.selectedItem.representedObject sizeValue];
    *upscale = [scaler.selectedItem.representedObject doubleValue];
    *fullscreen = controller.presentation.indexOfSelectedItem == 1;
    *hud = controller.hud.state == NSControlStateValueOn; *mods = controller.mods.state == NSControlStateValueOn;
    *game = controller.game;
    return YES;
}
#else
static BOOL showLauncher(NSBundle *bundle, NSArray<NSValue *> *resolutions, NSSize *size,
                         double *upscale, BOOL *fullscreen, BOOL *hud, BOOL fixedHUD
                         ) {
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSAlert *alert = [NSAlert new];
    alert.messageText = gameName;
    alert.icon = app.applicationIconImage;
    [alert addButtonWithTitle:localized(@"Starten", @"Play")];
    [alert addButtonWithTitle:localized(@"Abbrechen", @"Cancel")].keyEquivalent = @"\033";

    NSView *controls = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 348, 241)];
    NSString *gameVersion = [bundle objectForInfoDictionaryKey:@"PCNativeGameVersion"];
    NSString *appVersion = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    label([localized(@"Spielversion ", @"Game version ") stringByAppendingString:gameVersion],
          controls, NSMakeRect(0, 221, 348, 18));
    label([localized(@"App-Version ", @"App version ") stringByAppendingString:appVersion],
          controls, NSMakeRect(0, 202, 348, 18)).textColor = NSColor.secondaryLabelColor;

    label(localized(@"Darstellung", @"Display mode"), controls, NSMakeRect(0, 174, 348, 18));
    NSPopUpButton *presentation = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 148, 348, 26) pullsDown:NO];
    [presentation addItemsWithTitles:@[localized(@"Fenster", @"Window"), localized(@"Vollbild", @"Fullscreen")]];
    [presentation selectItemAtIndex:*fullscreen ? 1 : 0];
    [controls addSubview:presentation];

    label(localized(@"Renderauflösung", @"Render resolution"), controls, NSMakeRect(0, 123, 348, 18));
    NSPopUpButton *resolution = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 97, 348, 26) pullsDown:NO];
    NSMenuItem *selection = nil;
    for (NSValue *value in resolutions) {
        [resolution addItemWithTitle:resolutionTitle(value.sizeValue)];
        NSMenuItem *item = resolution.lastItem;
        item.representedObject = value;
        if (NSEqualSizes(value.sizeValue, *size)) selection = item;
    }
    [resolution selectItem:selection];
    [controls addSubview:resolution];

    label(@"MetalFX", controls, NSMakeRect(0, 72, 348, 18));
    NSPopUpButton *scaler = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 46, 348, 26) pullsDown:NO];
    scaler.autoenablesItems = NO;
    [scaler addItemsWithTitles:@[localized(@"Aus", @"Off"), localized(@"1,5 ×", @"1.5 ×"), @"2 ×"]];
    scaler.itemArray[0].representedObject = @1.0;
    scaler.itemArray[1].representedObject = @1.5;
    scaler.itemArray[2].representedObject = @2.0;
    [scaler selectItemAtIndex:*upscale == 2.0 ? 2 : *upscale == 1.5 ? 1 : 0];
    [controls addSubview:scaler];
    NSTextField *output = label(@"", controls, NSMakeRect(0, 24, 348, 20));
    output.textColor = NSColor.secondaryLabelColor;
    PharaohDisplaySelection *displaySelection = [PharaohDisplaySelection new];
    displaySelection.resolution = resolution;
    displaySelection.upscale = scaler;
    displaySelection.output = output;
    resolution.target = displaySelection;
    resolution.action = @selector(updateOutput:);
    scaler.target = displaySelection;
    scaler.action = @selector(updateOutput:);
    [displaySelection updateOutput:nil];

    NSButton *showHUD = [NSButton checkboxWithTitle:localized(@"Metal-HUD anzeigen", @"Show Metal HUD")
                                            target:nil action:NULL];
    showHUD.frame = NSMakeRect(0, 0, 348, 22);
    showHUD.state = *hud ? NSControlStateValueOn : NSControlStateValueOff;
    showHUD.enabled = !fixedHUD;
    [controls addSubview:showHUD];
    alert.accessoryView = controls;
    alert.window.initialFirstResponder = presentation;
    [app activate];
    if ([alert runModal] != NSAlertFirstButtonReturn) return NO;
    [displaySelection updateOutput:nil];
    *size = [resolution.selectedItem.representedObject sizeValue];
    *upscale = [scaler.selectedItem.representedObject doubleValue];
    *fullscreen = presentation.indexOfSelectedItem == 1;
    *hud = showHUD.state == NSControlStateValueOn;
    return YES;
}

#endif

static BOOL prepareRuntime(NSURL *game, NSURL *runtime, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSURL *> *entries = [fm contentsOfDirectoryAtURL:game includingPropertiesForKeys:nil options:0 error:error];
    if (!entries) return NO;
    for (NSURL *entry in entries) {
        if ([entry.lastPathComponent hasPrefix:@"."]) continue;
        NSURL *target = [runtime URLByAppendingPathComponent:entry.lastPathComponent];
        NSString *oldLink = [fm destinationOfSymbolicLinkAtPath:target.path error:NULL];
        if ([entry.lastPathComponent isEqualToString:guestName]) {
            if (oldLink && ![fm removeItemAtURL:target error:error]) return NO;
            NSData *image = [NSData dataWithContentsOfURL:entry options:0 error:error];
            if (!image || ![image writeToURL:target options:NSDataWritingAtomic error:error]) return NO;
            continue;
        }
        if ([oldLink isEqualToString:entry.path]) continue;
        if (oldLink && ![fm removeItemAtURL:target error:error]) return NO;
        if (![fm createSymbolicLinkAtPath:target.path withDestinationPath:entry.path error:error]) return NO;
    }
    return YES;
}

static BOOL updateDisplayConfig(NSBundle *bundle, NSURL *state, NSSize resolution, BOOL fullscreen, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *profile = [state URLByAppendingPathComponent:@"users/wintomac/AppData/LocalLow/Triskell Interactive/Pharaoh/LocalProfile"
                                          isDirectory:YES];
    NSURL *configURL = [profile URLByAppendingPathComponent:@"pharaoh_config.json"];
    NSURL *source = [fm fileExistsAtPath:configURL.path] ? configURL :
                    [bundle.resourceURL URLByAppendingPathComponent:@"PharaohDefaultConfig.json"];
    NSData *encoded = [NSData dataWithContentsOfURL:source options:0 error:error];
    if (!encoded) return NO;
    id object = [NSJSONSerialization JSONObjectWithData:encoded options:NSJSONReadingMutableContainers error:error];
    if (!object) return NO;
    NSMutableDictionary *config = [object isKindOfClass:NSMutableDictionary.class] ? object : nil;
    NSMutableDictionary *graphics = config[@"Graphics"];
    if (![graphics isKindOfClass:NSMutableDictionary.class]) {
        if (error) *error = [NSError errorWithDomain:@"org.pcnative.pharaoh-a-new-era" code:1
            userInfo:@{NSLocalizedDescriptionKey:localized(@"Ungültige Grafikeinstellungen in pharaoh_config.json.",
                                                          @"Invalid graphics settings in pharaoh_config.json.")}];
        return NO;
    }
    graphics[@"Width"] = @((NSInteger)resolution.width);
    graphics[@"Height"] = @((NSInteger)resolution.height);
    graphics[@"FullScreenMode"] = @(fullscreen ? 1 : 3);
    NSData *updated = [NSJSONSerialization dataWithJSONObject:config options:NSJSONWritingPrettyPrinted error:error];
    return updated &&
        [fm createDirectoryAtURL:profile withIntermediateDirectories:YES attributes:nil error:error] &&
        [updated writeToURL:configURL options:NSDataWritingAtomic error:error];
}

static NSString *sandboxProfile(NSString *bundlePath) {
    NSString *escaped = [bundlePath stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    return [NSString stringWithFormat:@"(version 1) (allow default) (deny network*) (deny file-write* (subpath \"%@\"))", escaped];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        NSFileManager *fm = NSFileManager.defaultManager;
        german = [NSLocale.preferredLanguages.firstObject hasPrefix:@"de"];
#if PHARAOH_WRAPPER
        PharaohSelectHostLocale(NSLocale.preferredLanguages.firstObject);
#endif
        NSDictionary<NSString *, NSString *> *inherited = NSProcessInfo.processInfo.environment;

        NSURL *state = [[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject
                       URLByAppendingPathComponent:@"PCNative/Pharaoh A New Era" isDirectory:YES];
        if (inherited[@"PCNATIVE_STATE_DIR"].length)
            state = [NSURL fileURLWithPath:inherited[@"PCNATIVE_STATE_DIR"] isDirectory:YES];
        BOOL muted = [inherited[@"PCNATIVE_TEST_MUTED"] isEqualToString:@"1"];
        BOOL interactive = YES;
        BOOL diagnostics = [inherited[@"PCNATIVE_CONSOLE"] isEqualToString:@"1"];
        NSNumber *overrideHUD = inherited[@"MTL_HUD_ENABLED"] ? @([inherited[@"MTL_HUD_ENABLED"] isEqualToString:@"1"]) : nil;
        NSNumber *overrideFullscreen = nil;
        NSNumber *overrideUpscale = nil;
        NSSize overrideSize = NSZeroSize;
#if PHARAOH_WRAPPER
        NSURL *importSource = nil;
        BOOL importOnly = NO;
        NSURL *modSource = nil;
        NSNumber *overrideMods = nil;
#endif
        for (int i = 1; i < argc; ++i) {
            NSString *arg = @(argv[i]);
            if ([arg isEqualToString:@"--play"]) interactive = NO;
#if PHARAOH_WRAPPER
            else if ([arg isEqualToString:@"--import"] && i + 1 < argc)
                importSource = [NSURL fileURLWithPath:@(argv[++i]) isDirectory:YES];
            else if ([arg isEqualToString:@"--import-only"]) { importOnly = YES; interactive = NO; }
            else if ([arg isEqualToString:@"--import-mods"] && i + 1 < argc)
                modSource = [NSURL fileURLWithPath:@(argv[++i]) isDirectory:YES];
            else if ([arg isEqualToString:@"--mods"]) overrideMods = @YES;
            else if ([arg isEqualToString:@"--no-mods"]) overrideMods = @NO;
#endif
            else if ([arg isEqualToString:@"--state"] && i + 1 < argc)
                state = [NSURL fileURLWithPath:@(argv[++i]) isDirectory:YES];
            else if ([arg isEqualToString:@"--mute"]) muted = YES;
            else if ([arg isEqualToString:@"--metal-hud"]) overrideHUD = @YES;
            else if ([arg isEqualToString:@"--no-metal-hud"]) overrideHUD = @NO;
            else if ([arg isEqualToString:@"--fullscreen"]) overrideFullscreen = @YES;
            else if ([arg isEqualToString:@"--windowed"]) overrideFullscreen = @NO;
            else if ([arg isEqualToString:@"--diagnostics"]) diagnostics = YES;
            else if ([arg isEqualToString:@"--upscale"] && i + 1 < argc &&
                     (overrideUpscale = parseUpscale(@(argv[++i])))) {}
            else if ([arg isEqualToString:@"--resolution"] && i + 1 < argc &&
                     parseResolution(@(argv[++i]), &overrideSize)) {}
            else return fail([NSString stringWithFormat:@"Invalid argument %@", arg], NO);
        }
        if (muted) overrideHUD = @YES;

        NSError *error = nil;
        NSURL *runtime = [state URLByAppendingPathComponent:@"Runtime" isDirectory:YES];
        NSURL *cache = [state URLByAppendingPathComponent:@"ShaderCache" isDirectory:YES];
        for (NSURL *directory in @[runtime, cache])
            if (![fm createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error])
                return fail(error.localizedDescription, interactive);

        int lock = open([state URLByAppendingPathComponent:@"running.lock"].fileSystemRepresentation,
                        O_WRONLY | O_CREAT, 0600);
        if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) < 0)
            return fail(localized(@"Das Spiel läuft bereits.", @"The game is already running."), interactive);

#if PHARAOH_WRAPPER
        for (NSString *relative in @[@"BepInEx/core", @"BepInEx/plugins", @"BepInEx/config", @"ModResources"]) {
            NSURL *directory = [PharaohModsFolder(state) URLByAppendingPathComponent:relative isDirectory:YES];
            if (![fm createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error])
                return fail(error.localizedDescription, interactive);
        }
        if (importOnly && !importSource && !modSource) return fail(@"--import-only requires --import or --import-mods", NO);
        NSURL *game = NULL;
        if (!interactive || importSource) {
            game = PharaohImportedGame(bundle, state, importSource, interactive, importSource != nil, &error);
            if (!game) return error ? fail(error.localizedDescription, interactive) : 0;
        } else game = PharaohReadyGame(bundle, state);
        if (modSource && !PharaohImportMods(state, modSource, &error)) return fail(error.localizedDescription, interactive);
        if (importOnly) return 0;
#else
        NSURL *game = [bundle.resourceURL URLByAppendingPathComponent:@"GameData" isDirectory:YES];
#endif
        NSURL *settingsURL = [state URLByAppendingPathComponent:@"Launcher.plist"];
        NSDictionary *settings = [NSDictionary dictionaryWithContentsOfURL:settingsURL] ?: @{};
        NSSize size = NSMakeSize(1280, 720);
        if (settings[@"Resolution"]) parseResolution(settings[@"Resolution"], &size);
        if (overrideSize.width) size = overrideSize;
        NSNumber *storedUpscale = [settings[@"MetalFXScale"] isKindOfClass:NSNumber.class] ? settings[@"MetalFXScale"] : @1.0;
        double upscale = (overrideUpscale ?: storedUpscale).doubleValue;
        if (upscale != 1.5 && upscale != 2.0) upscale = 1.0;
        if (!upscaleFits(size, upscale)) {
            if (overrideUpscale)
                return fail(localized(@"Die MetalFX-Ausgabe überschreitet 16384 Pixel.",
                                      @"MetalFX output exceeds 16384 pixels."), interactive);
            upscale = 1.0;
        }
        NSArray<NSValue *> *resolutions = availableResolutions(size);
        BOOL fullscreen = overrideFullscreen ? overrideFullscreen.boolValue : [settings[@"Fullscreen"] boolValue];
        BOOL hud = overrideHUD ? overrideHUD.boolValue : [settings[@"MetalHUD"] boolValue];
#if PHARAOH_WRAPPER
        BOOL mods = overrideMods ? overrideMods.boolValue : [settings[@"ModsEnabled"] boolValue];
        if (modSource && !overrideMods) mods = YES;
#endif
        if (interactive) {
#if PHARAOH_WRAPPER
            if (!showWrapperLauncher(bundle, resolutions, &size, &upscale, &fullscreen, &hud, overrideHUD != nil,
                                     state, &game, &mods)) return 0;
#else
            if (!showLauncher(bundle, resolutions, &size, &upscale, &fullscreen, &hud, overrideHUD != nil)) return 0;
#endif
            NSDictionary *saved = @{@"Resolution": [NSString stringWithFormat:@"%.0fx%.0f", size.width, size.height],
                                     @"Fullscreen": @(fullscreen),
                                     @"MetalFXScale": @(upscale),
                                     @"MetalHUD": overrideHUD ? (settings[@"MetalHUD"] ?: @NO) : @(hud)
#if PHARAOH_WRAPPER
                                     , @"ModsEnabled": @(mods)
#endif
                                     };
            NSData *encoded = [NSPropertyListSerialization dataWithPropertyList:saved
                                      format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
            if (!encoded || ![encoded writeToURL:settingsURL options:NSDataWritingAtomic error:&error])
                return fail(error.localizedDescription, interactive);
        }

        if (!updateDisplayConfig(bundle, state, size, fullscreen, &error))
            return fail(error.localizedDescription ?: localized(@"Grafikeinstellungen konnten nicht gespeichert werden.",
                                                                 @"Could not save graphics settings."), interactive);

        if (!prepareRuntime(game, runtime, &error))
            return fail(error.localizedDescription ?: localized(@"Spieldaten fehlen.", @"Game data is missing."), interactive);
#if PHARAOH_WRAPPER
        if (!prepareRuntime([bundle.resourceURL URLByAppendingPathComponent:@"Renderer" isDirectory:YES], runtime, &error))
            return fail(error.localizedDescription, interactive);
        if (!PharaohPrepareMods(state, runtime, mods, &error)) return fail(error.localizedDescription, interactive);
#endif
        NSURL *host = [[bundle.executableURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"pharaoh-arm64"];
        NSURL *image = [runtime URLByAppendingPathComponent:guestName];
        if (![fm isExecutableFileAtPath:host.path] || ![fm fileExistsAtPath:image.path])
            return fail(localized(@"Spieldateien fehlen.", @"Game files are missing."), interactive);

        for (NSString *name in inherited)
            for (NSString *prefix in @[@"WINTOMAC_", @"Steam", @"STEAM_", @"GC_", @"DYLD_", @"MONO_", @"DXMT_"])
                if ([name hasPrefix:prefix]) {
                    unsetenv(name.UTF8String);
                    break;
                }
        NSMutableDictionary *environment = [@{
            @"WINTOMAC_ROOT":runtime.path, @"WINTOMAC_DATA_DIR":state.path, @"WINTOMAC_APPNAME":gameName,
            @"WINTOMAC_DLLPATH":runtime.path, @"WINTOMAC_BUNDLED_ONLY":@"1",
            @"WINTOMAC_REGISTRY":[state URLByAppendingPathComponent:@"user.reg"].path,
            @"WINTOMAC_JIT":@"interp-control", @"WINTOMAC_JIT_THRESHOLD":@"48",
            @"MONO_ENV_OPTIONS":@"--interp", @"MONO_DEBUG":@"explicit-null-checks",
            @"PCNATIVE_DXMT_HOST":[bundle.privateFrameworksURL URLByAppendingPathComponent:@"PCNativeDXMT.dylib"].path,
            @"DXMT_LOG_PATH":state.path, @"DXMT_SHADER_CACHE_PATH":cache.path,
            @"DXMT_USE_DEFAULT_METAL_CACHE":@"1",
            @"MTL_HUD_ENABLED":hud ? @"1" : @"0",
            @"SteamAppId":@"1351080", @"SteamGameId":@"1351080",
            @"WINTOMAC_IMAGE_MAP_RETRIES":@"3",
            @"WINTOMAC_DISPLAY_MODES":guestDisplayModes(resolutions, upscale),
            @"PCNATIVE_INTRO_UNAVAILABLE":@"1",
        } mutableCopy];
#if PHARAOH_WRAPPER
        environment[@"PCNATIVE_MODS_ENABLED"] = mods ? @"1" : @"0";
#else
        unsetenv("PCNATIVE_MODS_ENABLED");
#endif
        [environment addEntriesFromDictionary:upscaleEnvironment(upscale)];
        if (muted) {
            environment[@"SDL_AUDIO_DRIVER"] = @"dummy";
            environment[@"SDL_AUDIODRIVER"] = @"dummy";
            environment[@"WINTOMAC_AUDIO_NULL"] = @"1";
        }
        if (diagnostics) {
            char directory[PATH_MAX];
            int length = snprintf(directory, sizeof(directory), "%s/Diagnostics-XXXXXX", state.fileSystemRepresentation);
            if (length < 0 || (size_t)length >= sizeof(directory))
                return fail(localized(@"Diagnosepfad ist zu lang.", @"Diagnostics path is too long."), interactive);
            if (!mkdtemp(directory)) return fail(@(strerror(errno)), interactive);
            NSString *diagnosticPath = @(directory);
            environment[@"WINTOMAC_DIAGNOSTIC_DIR"] = diagnosticPath;
            environment[@"WINTOMAC_FRAME_LOG"] = [diagnosticPath stringByAppendingPathComponent:@"frames.tsv"];
            printf("Diagnostics: %s\n", directory);
            fflush(stdout);
        }
        for (NSString *name in environment)
            setenv(name.UTF8String, [environment[name] UTF8String], 1);

        if (chdir(runtime.fileSystemRepresentation))
            return fail(@(strerror(errno)), interactive);
        if (interactive && !diagnostics) {
            NSURL *log = [state URLByAppendingPathComponent:@"Player.log"];
            if (!freopen(log.fileSystemRepresentation, "w", stdout) || dup2(STDOUT_FILENO, STDERR_FILENO) < 0)
                return fail(@(strerror(errno)), interactive);
        }
        NSMutableArray<NSString *> *arguments = [@[
            @"/usr/bin/sandbox-exec", @"-p", sandboxProfile(bundle.bundlePath),
            host.path, image.path, @"-force-d3d11",
            @"-screen-fullscreen", fullscreen ? @"1" : @"0",
            @"-screen-width", [NSString stringWithFormat:@"%.0f", size.width],
            @"-screen-height", [NSString stringWithFormat:@"%.0f", size.height],
            @"-logFile", @"-"
        ] mutableCopy];
        if (muted) [arguments addObject:@"-noaudio"];
        char **execArguments = calloc(arguments.count + 1, sizeof(*execArguments));
        if (!execArguments) return fail(@(strerror(errno)), interactive);
        for (NSUInteger i = 0; i < arguments.count; ++i)
            execArguments[i] = (char *)arguments[i].UTF8String;
        execv(execArguments[0], execArguments);
        return fail(@(strerror(errno)), interactive);
    }
}
