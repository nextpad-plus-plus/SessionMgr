// SettingsWindow.mm — Settings dialog (Image #2).
//
// Layout: 8 checkboxes in 3 columns, then Session folder field + browse btn,
// then Session file extension field, then OK / Cancel. The 6 always-on
// checkboxes are enabled; the 3 v1.1 features (Show in title/status, Use
// context menu, Global properties) are visible but disabled with a tooltip
// so users see they exist and know they're deferred.

#import "SettingsWindow.h"
#import "SessionMgr.h"
#import "SettingsStore.h"

@interface SMSettingsWindowController () <NSTextFieldDelegate>
@property (nonatomic, strong) NSButton    *autoSaveChk;
@property (nonatomic, strong) NSButton    *autoLoadChk;
@property (nonatomic, strong) NSButton    *licChk;
@property (nonatomic, strong) NSButton    *lwcChk;
@property (nonatomic, strong) NSButton    *titleBarChk;     // v1.1 — disabled
@property (nonatomic, strong) NSButton    *statusBarChk;    // v1.1 — disabled
@property (nonatomic, strong) NSButton    *globalPropsChk;  // v1.1 — disabled
@property (nonatomic, strong) NSButton    *ctxMenuChk;      // not planned — disabled
@property (nonatomic, strong) NSButton    *backupChk;

@property (nonatomic, strong) NSTextField *folderField;
@property (nonatomic, strong) NSButton    *folderBrowseButton;
@property (nonatomic, strong) NSTextField *extensionField;

@property (nonatomic, strong) NSButton    *okButton;
@property (nonatomic, strong) NSButton    *cancelButton;
@end

@implementation SMSettingsWindowController

- (instancetype)init {
    NSInteger w = MAX(560, cfg_getInt(kSettingsDialogWidth));
    NSInteger h = MAX(260, cfg_getInt(kSettingsDialogHeight));
    NSRect rect = NSMakeRect(0, 0, w, h);
    NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                       NSWindowStyleMaskResizable | NSWindowStyleMaskUtilityWindow;
    NSWindow *win = [[NSPanel alloc] initWithContentRect:rect
                                                styleMask:style
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"Session Manager Settings";
    win.minSize = NSMakeSize(540, 240);
    win.frameAutosaveName = @"SessionMgrSettingsWindow";
    win.releasedWhenClosed = NO;

    self = [super initWithWindow:win];
    if (!self) return nil;
    [self buildUI];
    [self loadStateFromSettings];
    return self;
}

- (void)buildUI {
    NSView *root = self.window.contentView;

    auto chk = ^NSButton *(NSString *title) {
        NSButton *b = [NSButton checkboxWithTitle:title target:nil action:nil];
        b.translatesAutoresizingMaskIntoConstraints = NO;
        return b;
    };

    self.autoSaveChk     = chk(@"Auto save");
    self.autoLoadChk     = chk(@"Auto load");
    self.licChk          = chk(@"Load into current");
    self.lwcChk          = chk(@"Load without closing");
    self.titleBarChk     = chk(@"Show in title bar");
    self.statusBarChk    = chk(@"Show in status bar");
    self.globalPropsChk  = chk(@"Global properties");
    self.ctxMenuChk      = chk(@"Use context menu");
    self.backupChk       = chk(@"Backup on startup");

    // Gray out features deferred or not planned for the macOS port; tooltip
    // explains so the user isn't confused.
    NSString *deferred = @"Deferred — not available in v1.0 of the macOS port.";
    NSString *notPlanned = @"Not available on macOS — different context-menu model.";
    self.titleBarChk.enabled    = NO; self.titleBarChk.toolTip    = deferred;
    self.statusBarChk.enabled   = NO; self.statusBarChk.toolTip   = deferred;
    self.globalPropsChk.enabled = NO; self.globalPropsChk.toolTip = deferred;
    self.ctxMenuChk.enabled     = NO; self.ctxMenuChk.toolTip     = notPlanned;

    // 4×3 grid of checkboxes.
    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[self.autoSaveChk, self.licChk,  self.titleBarChk,    self.globalPropsChk],
        @[self.autoLoadChk, self.lwcChk,  self.statusBarChk,   self.ctxMenuChk],
        @[self.backupChk,   [NSGridCell emptyContentView],
                            [NSGridCell emptyContentView],
                            [NSGridCell emptyContentView]],
    ]];
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    grid.columnSpacing = 20;
    grid.rowSpacing = 4;

    // Session files folder row.
    NSTextField *folderLabel = [NSTextField labelWithString:@"Session files folder"];
    folderLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.folderField = [[NSTextField alloc] init];
    self.folderField.translatesAutoresizingMaskIntoConstraints = NO;
    self.folderField.placeholderString = @"~/Library/Application Support/Nextpad++/plugins/Config/SessionMgr/sessions/";
    self.folderField.delegate = self;

    self.folderBrowseButton = [NSButton buttonWithTitle:@"…"
                                                  target:self
                                                  action:@selector(onBrowseClicked:)];
    self.folderBrowseButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.folderBrowseButton.bezelStyle = NSBezelStyleRounded;

    // Session file extension row.
    NSTextField *extLabel = [NSTextField labelWithString:@"Session file extension"];
    extLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.extensionField = [[NSTextField alloc] init];
    self.extensionField.translatesAutoresizingMaskIntoConstraints = NO;
    self.extensionField.placeholderString = @".nextpad-session";

    // OK / Cancel row.
    self.okButton = [NSButton buttonWithTitle:@"OK"
                                        target:self action:@selector(onOkClicked:)];
    self.okButton.bezelStyle = NSBezelStyleRounded;
    self.okButton.keyEquivalent = @"\r";
    self.okButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.cancelButton = [NSButton buttonWithTitle:@"Cancel"
                                            target:self action:@selector(onCancelClicked:)];
    self.cancelButton.bezelStyle = NSBezelStyleRounded;
    self.cancelButton.keyEquivalent = @"\e";
    self.cancelButton.translatesAutoresizingMaskIntoConstraints = NO;

    [root addSubview:grid];
    [root addSubview:folderLabel];
    [root addSubview:self.folderBrowseButton];
    [root addSubview:self.folderField];
    [root addSubview:extLabel];
    [root addSubview:self.extensionField];
    [root addSubview:self.okButton];
    [root addSubview:self.cancelButton];

    CGFloat M = 16;
    [NSLayoutConstraint activateConstraints:@[
        // Checkbox grid at the top
        [grid.topAnchor      constraintEqualToAnchor:root.topAnchor constant:M],
        [grid.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor constant:M],
        [grid.trailingAnchor constraintLessThanOrEqualToAnchor:root.trailingAnchor constant:-M],

        // Session files folder label
        [folderLabel.topAnchor     constraintEqualToAnchor:grid.bottomAnchor constant:M],
        [folderLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:M],

        // Browse button + folder field
        [self.folderBrowseButton.topAnchor     constraintEqualToAnchor:folderLabel.bottomAnchor constant:6],
        [self.folderBrowseButton.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:M],
        [self.folderBrowseButton.widthAnchor   constraintEqualToConstant:32],

        [self.folderField.centerYAnchor constraintEqualToAnchor:self.folderBrowseButton.centerYAnchor],
        [self.folderField.leadingAnchor  constraintEqualToAnchor:self.folderBrowseButton.trailingAnchor constant:8],
        [self.folderField.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-M],
        [self.folderField.heightAnchor   constraintGreaterThanOrEqualToConstant:22],

        // Extension label + field
        [extLabel.topAnchor     constraintEqualToAnchor:self.folderField.bottomAnchor constant:12],
        [extLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:M],

        [self.extensionField.topAnchor      constraintEqualToAnchor:extLabel.bottomAnchor constant:6],
        [self.extensionField.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor constant:M],
        [self.extensionField.widthAnchor    constraintEqualToConstant:200],
        [self.extensionField.heightAnchor   constraintGreaterThanOrEqualToConstant:22],

        // OK / Cancel at the bottom right
        [self.okButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-M],
        [self.okButton.bottomAnchor   constraintEqualToAnchor:root.bottomAnchor constant:-M],
        [self.okButton.widthAnchor    constraintGreaterThanOrEqualToConstant:80],

        [self.cancelButton.trailingAnchor constraintEqualToAnchor:self.okButton.leadingAnchor constant:-8],
        [self.cancelButton.centerYAnchor  constraintEqualToAnchor:self.okButton.centerYAnchor],
        [self.cancelButton.widthAnchor    constraintGreaterThanOrEqualToConstant:80],
    ]];
}

- (void)loadStateFromSettings {
    auto onOff = ^(NSButton *b, BOOL on) { b.state = on ? NSControlStateValueOn : NSControlStateValueOff; };
    onOff(self.autoSaveChk,     cfg_getBool(kAutomaticSave));
    onOff(self.autoLoadChk,     cfg_getBool(kAutomaticLoad));
    onOff(self.licChk,          cfg_getBool(kLoadIntoCurrent));
    onOff(self.lwcChk,          cfg_getBool(kLoadWithoutClosing));
    onOff(self.titleBarChk,     cfg_getBool(kShowInTitlebar));
    onOff(self.statusBarChk,    cfg_getBool(kShowInStatusbar));
    onOff(self.globalPropsChk,  cfg_getBool(kUseGlobalProperties));
    onOff(self.ctxMenuChk,      cfg_getBool(kUseContextMenu));
    onOff(self.backupChk,       cfg_getBool(kBackupOnStartup));

    self.folderField.stringValue    = cfg_getString(kSessionDirectory);
    self.extensionField.stringValue = cfg_getString(kSessionExtension);
}

// ── Button actions ─────────────────────────────────────────────────────────
- (void)onBrowseClicked:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.canChooseDirectories = YES;
    p.canChooseFiles = NO;
    p.allowsMultipleSelection = NO;
    p.prompt = @"Choose";
    NSString *cur = self.folderField.stringValue;
    if (cur.length && [[NSFileManager defaultManager] fileExistsAtPath:cur])
        p.directoryURL = [NSURL fileURLWithPath:cur];

    NSModalResponse r = [p runModal];
    if (r != NSModalResponseOK) return;
    NSString *picked = p.URL.path;
    if (![picked hasSuffix:@"/"]) picked = [picked stringByAppendingString:@"/"];
    self.folderField.stringValue = picked;
}

- (void)onOkClicked:(id)sender {
    auto isOn = ^BOOL(NSButton *b) { return b.state == NSControlStateValueOn; };
    cfg_setBool(kAutomaticSave,     isOn(self.autoSaveChk));
    cfg_setBool(kAutomaticLoad,     isOn(self.autoLoadChk));
    cfg_setBool(kLoadIntoCurrent,   isOn(self.licChk));
    cfg_setBool(kLoadWithoutClosing, isOn(self.lwcChk));
    cfg_setBool(kBackupOnStartup,   isOn(self.backupChk));
    // The disabled v1.1 checkboxes are not committed back — leave their
    // settings as-is so a future macOS version that supports them inherits
    // the user's prior intent.

    NSString *newDir = [self.folderField.stringValue
                        stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *newExt = [self.extensionField.stringValue
                        stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL dirChanged = ![newDir isEqualToString:cfg_getString(kSessionDirectory)];
    BOOL extChanged = ![newExt isEqualToString:cfg_getString(kSessionExtension)];

    if (dirChanged) {
        if (!cfg_setSessionDirectory(newDir)) {
            [self showError:@"Could not create the sessions directory."];
            return;
        }
    }
    if (extChanged)
        cfg_setSessionExtension(newExt);

    if (dirChanged || extChanged)
        sm_readSessionDirectory(NO);

    cfg_saveIfDirty();
    [self.window orderOut:nil];
}

- (void)onCancelClicked:(id)sender {
    // Reset the visible state from settings, then close — discards any
    // edits since the dialog was opened.
    [self loadStateFromSettings];
    [self.window orderOut:nil];
}

- (void)showError:(NSString *)message {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Session Manager";
    a.informativeText = message ?: @"Unknown error";
    a.alertStyle = NSAlertStyleWarning;
    [a runModal];
}

- (void)windowDidResize:(NSNotification *)n {
    NSRect r = self.window.frame;
    cfg_setInt(kSettingsDialogWidth,  (NSInteger)r.size.width);
    cfg_setInt(kSettingsDialogHeight, (NSInteger)r.size.height);
}

@end
