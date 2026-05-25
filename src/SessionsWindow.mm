// SessionsWindow.mm — Sessions dialog (Image #1).
//
// Layout (programmatic, no XIB):
//   ┌── Title bar: "Session Manager" ────────────────────────────────────┐
//   │  ┌─ Filter combo ──────────────────────┐  [* ?]                    │
//   │  ┌─ Session table ─────────────────────┐  [Load]                   │
//   │  │ ◊ Default                           │  [Previous]               │
//   │  │ ◦ work                              │  [Save]                   │
//   │  │ · scratchpad                        │  [New]                    │
//   │  │ …                                   │  [Rename]                 │
//   │  │                                     │  [Delete]                 │
//   │  │                                     │  [Favorite]               │
//   │  │                                     │  [Close]                  │
//   │  └─────────────────────────────────────┘                           │
//   │  [ ] Load into current      (•) Sort by alpha                      │
//   │  [ ] Load without closing   ( ) Sort by date                       │
//   └──────────────────────────────────────────────────────────────────────┘
//
// Window is resizable; size is remembered via frameAutosaveName.

#import "SessionsWindow.h"
#import "SessionMgr.h"
#import "SessionStore.h"
#import "SettingsStore.h"

@interface SMSessionsWindowController () <NSTableViewDataSource, NSTableViewDelegate,
                                          NSComboBoxDataSource, NSComboBoxDelegate,
                                          NSTextFieldDelegate>
@property (nonatomic, strong) NSComboBox  *filterCombo;
@property (nonatomic, strong) NSButton    *wildcardCheck;
@property (nonatomic, strong) NSTableView *table;
@property (nonatomic, strong) NSScrollView *tableScroll;
@property (nonatomic, strong) NSButton    *loadButton;
@property (nonatomic, strong) NSButton    *previousButton;
@property (nonatomic, strong) NSButton    *saveButton;
@property (nonatomic, strong) NSButton    *addButton;
@property (nonatomic, strong) NSButton    *renameButton;
@property (nonatomic, strong) NSButton    *deleteButton;
@property (nonatomic, strong) NSButton    *favoriteButton;
@property (nonatomic, strong) NSButton    *closeButton;
@property (nonatomic, strong) NSButton    *licCheck;       // Load into current
@property (nonatomic, strong) NSButton    *lwcCheck;       // Load without closing
@property (nonatomic, strong) NSButton    *sortAlphaRadio;
@property (nonatomic, strong) NSButton    *sortDateRadio;

@property (nonatomic, copy)   NSArray<SMSessionItem *> *visibleItems;  // filtered/sorted
@end

@implementation SMSessionsWindowController

- (instancetype)init {
    NSInteger w = MAX(360, cfg_getInt(kSessionsDialogWidth));
    NSInteger h = MAX(420, cfg_getInt(kSessionsDialogHeight));
    NSRect rect = NSMakeRect(0, 0, w, h);
    NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                       NSWindowStyleMaskResizable | NSWindowStyleMaskUtilityWindow;
    NSWindow *win = [[NSPanel alloc] initWithContentRect:rect
                                                styleMask:style
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"Session Manager";
    win.minSize = NSMakeSize(340, 360);
    win.frameAutosaveName = @"SessionMgrSessionsWindow";
    win.releasedWhenClosed = NO;  // we hold the controller; reopen via showWindow:

    self = [super initWithWindow:win];
    if (!self) return nil;
    [self buildUI];
    [self loadStateFromSettings];
    [self refreshTable];
    return self;
}

// ── UI construction ────────────────────────────────────────────────────────
- (void)buildUI {
    NSView *root = self.window.contentView;

    // Filter combo + wildcard checkbox row.
    self.filterCombo = [[NSComboBox alloc] init];
    self.filterCombo.usesDataSource = YES;
    self.filterCombo.dataSource = self;
    self.filterCombo.delegate = self;
    self.filterCombo.completes = NO;
    self.filterCombo.translatesAutoresizingMaskIntoConstraints = NO;

    self.wildcardCheck = [NSButton checkboxWithTitle:@"* ?" target:self
                                              action:@selector(onWildcardToggled:)];
    self.wildcardCheck.translatesAutoresizingMaskIntoConstraints = NO;

    // Sessions table.
    self.table = [[NSTableView alloc] init];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.headerView = nil;
    self.table.usesAlternatingRowBackgroundColors = YES;
    self.table.allowsMultipleSelection = NO;
    self.table.target = self;
    self.table.doubleAction = @selector(onLoadClicked:);

    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    col.editable = NO;
    col.resizingMask = NSTableColumnAutoresizingMask;
    [self.table addTableColumn:col];

    self.tableScroll = [[NSScrollView alloc] init];
    self.tableScroll.documentView = self.table;
    self.tableScroll.hasVerticalScroller = YES;
    self.tableScroll.borderType = NSBezelBorder;
    self.tableScroll.translatesAutoresizingMaskIntoConstraints = NO;

    // Button column.
    self.loadButton     = [self pushButton:@"Load"     action:@selector(onLoadClicked:)     defaultButton:YES];
    self.previousButton = [self pushButton:@"Previous" action:@selector(onPreviousClicked:) defaultButton:NO];
    self.saveButton     = [self pushButton:@"Save"     action:@selector(onSaveClicked:)     defaultButton:NO];
    self.addButton      = [self pushButton:@"New"      action:@selector(onNewClicked:)      defaultButton:NO];
    self.renameButton   = [self pushButton:@"Rename"   action:@selector(onRenameClicked:)   defaultButton:NO];
    self.deleteButton   = [self pushButton:@"Delete"   action:@selector(onDeleteClicked:)   defaultButton:NO];
    self.favoriteButton = [self pushButton:@"Favorite" action:@selector(onFavoriteClicked:) defaultButton:NO];
    self.closeButton    = [self pushButton:@"Close"    action:@selector(onCloseClicked:)    defaultButton:NO];
    self.closeButton.keyEquivalent = @"\e";  // Esc

    NSArray<NSButton *> *cmdButtons = @[
        self.loadButton, self.previousButton, self.saveButton, self.addButton,
        self.renameButton, self.deleteButton, self.favoriteButton, self.closeButton
    ];
    NSStackView *buttonStack = [NSStackView stackViewWithViews:cmdButtons];
    buttonStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    buttonStack.alignment = NSLayoutAttributeLeading;
    buttonStack.distribution = NSStackViewDistributionFill;
    buttonStack.spacing = 4;
    buttonStack.translatesAutoresizingMaskIntoConstraints = NO;

    // NSStackView.alignment only controls horizontal X-position in a vertical
    // stack; it does NOT make arranged views the same width. Without explicit
    // width constraints each button sizes to its label's intrinsic width
    // (Previous/Favorite wider than Save/New). Pin every button's width to
    // the stack's so they render uniformly.
    for (NSButton *b in cmdButtons)
        [b.widthAnchor constraintEqualToAnchor:buttonStack.widthAnchor].active = YES;

    // Options row at the bottom.
    self.licCheck = [NSButton checkboxWithTitle:@"Load into current" target:self
                                         action:@selector(onLicToggled:)];
    self.lwcCheck = [NSButton checkboxWithTitle:@"Load without closing" target:self
                                         action:@selector(onLwcToggled:)];
    self.sortAlphaRadio = [NSButton radioButtonWithTitle:@"Sort by alpha" target:self
                                                  action:@selector(onSortAlpha:)];
    self.sortDateRadio  = [NSButton radioButtonWithTitle:@"Sort by date" target:self
                                                  action:@selector(onSortDate:)];

    for (NSButton *b in @[self.licCheck, self.lwcCheck, self.sortAlphaRadio, self.sortDateRadio])
        b.translatesAutoresizingMaskIntoConstraints = NO;

    [root addSubview:self.filterCombo];
    [root addSubview:self.wildcardCheck];
    [root addSubview:self.tableScroll];
    [root addSubview:buttonStack];
    [root addSubview:self.licCheck];
    [root addSubview:self.lwcCheck];
    [root addSubview:self.sortAlphaRadio];
    [root addSubview:self.sortDateRadio];

    // Auto Layout. The button column is fixed width (96pt). Everything else
    // is anchored to the window edges with 12pt margins.
    CGFloat M = 12;       // edge margin
    CGFloat GAP = 8;      // inter-element gap
    CGFloat BTNW = 96;    // button column width
    [NSLayoutConstraint activateConstraints:@[
        // Top row: filter combo + wildcard checkbox
        [self.filterCombo.topAnchor      constraintEqualToAnchor:root.topAnchor constant:M],
        [self.filterCombo.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor constant:M],
        [self.filterCombo.trailingAnchor constraintEqualToAnchor:buttonStack.leadingAnchor constant:-GAP],
        [self.filterCombo.heightAnchor   constraintGreaterThanOrEqualToConstant:24],

        [self.wildcardCheck.centerYAnchor constraintEqualToAnchor:self.filterCombo.centerYAnchor],
        [self.wildcardCheck.leadingAnchor constraintEqualToAnchor:buttonStack.leadingAnchor],

        // Button column anchored to the right
        [buttonStack.topAnchor      constraintEqualToAnchor:root.topAnchor constant:M],
        [buttonStack.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-M],
        [buttonStack.widthAnchor    constraintEqualToConstant:BTNW],

        // Table fills the middle below the filter, left of the buttons
        [self.tableScroll.topAnchor      constraintEqualToAnchor:self.filterCombo.bottomAnchor constant:GAP],
        [self.tableScroll.leadingAnchor  constraintEqualToAnchor:root.leadingAnchor constant:M],
        [self.tableScroll.trailingAnchor constraintEqualToAnchor:buttonStack.leadingAnchor constant:-GAP],
        [self.tableScroll.bottomAnchor   constraintEqualToAnchor:self.licCheck.topAnchor constant:-GAP],

        // Options grid at the bottom
        [self.licCheck.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:M],
        [self.licCheck.bottomAnchor  constraintEqualToAnchor:self.lwcCheck.topAnchor constant:-4],

        [self.lwcCheck.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:M],
        [self.lwcCheck.bottomAnchor  constraintEqualToAnchor:root.bottomAnchor constant:-M],

        [self.sortAlphaRadio.leadingAnchor constraintEqualToAnchor:root.centerXAnchor],
        [self.sortAlphaRadio.firstBaselineAnchor constraintEqualToAnchor:self.licCheck.firstBaselineAnchor],

        [self.sortDateRadio.leadingAnchor constraintEqualToAnchor:root.centerXAnchor],
        [self.sortDateRadio.firstBaselineAnchor constraintEqualToAnchor:self.lwcCheck.firstBaselineAnchor],
    ]];
}

- (NSButton *)pushButton:(NSString *)title action:(SEL)action defaultButton:(BOOL)isDefault {
    NSButton *b = [NSButton buttonWithTitle:title target:self action:action];
    b.bezelStyle = NSBezelStyleRounded;
    b.translatesAutoresizingMaskIntoConstraints = NO;
    if (isDefault) b.keyEquivalent = @"\r";
    return b;
}

- (void)loadStateFromSettings {
    self.wildcardCheck.state  = cfg_getBool(kUseFilterWildcards) ? NSControlStateValueOn : NSControlStateValueOff;
    self.licCheck.state       = cfg_getBool(kLoadIntoCurrent)    ? NSControlStateValueOn : NSControlStateValueOff;
    self.lwcCheck.state       = cfg_getBool(kLoadWithoutClosing) ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL alpha                = cfg_isSortAlpha();
    self.sortAlphaRadio.state = alpha ? NSControlStateValueOn  : NSControlStateValueOff;
    self.sortDateRadio.state  = alpha ? NSControlStateValueOff : NSControlStateValueOn;

    // Seed the combo with the first filter, if any.
    NSArray<NSString *> *filters = cfg_listAll(SMC_Filters);
    if (filters.count > 0)
        self.filterCombo.stringValue = filters[0];
    else
        self.filterCombo.stringValue = @"*";
    [self.filterCombo reloadData];
}

// ── Table / list refresh ───────────────────────────────────────────────────
- (void)refreshTable {
    NSString *filter = self.filterCombo.stringValue.length ? self.filterCombo.stringValue : @"*";
    BOOL useWild = self.wildcardCheck.state == NSControlStateValueOn;
    ss_applyFilter(filter, useWild);
    self.visibleItems = ss_visible();
    [self.table reloadData];

    // Re-select the current session if visible; else first row.
    NSInteger selectRow = 0;
    NSInteger curIdx = sm_currentIndex();
    if (curIdx >= 0) {
        SMSessionItem *cur = ss_at(curIdx);
        if (cur) {
            NSUInteger pos = [self.visibleItems indexOfObject:cur];
            if (pos != NSNotFound) selectRow = (NSInteger)pos;
        }
    }
    if (self.visibleItems.count > 0) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selectRow]
                byExtendingSelection:NO];
        [self.table scrollRowToVisible:selectRow];
    }
}

- (SMSessionItem *)selectedItem {
    NSInteger row = self.table.selectedRow;
    if (row < 0 || row >= (NSInteger)self.visibleItems.count) return nil;
    return self.visibleItems[row];
}

// ── Mark glyph rendering ───────────────────────────────────────────────────
// Two-cell-wide prefix so items align even when no mark applies. Marks come
// from the configurable codepoints in settings; defaults match the docs.
- (NSString *)markStringForItem:(SMSessionItem *)it withIndex:(NSInteger)realIndex {
    NSInteger cur = sm_currentIndex();
    NSInteger prv = sm_previousIndex();
    NSInteger def = sm_defaultIndex();
    BOOL isFav = it.isFavorite;

    auto charFromInt = ^NSString *(NSInteger codepoint) {
        if (codepoint <= 0) return @"";
        unichar c = (unichar)codepoint;
        return [NSString stringWithCharacters:&c length:1];
    };

    NSString *glyph = nil;
    if (realIndex == cur)
        glyph = charFromInt(cfg_getInt(isFav ? kCurrentFavMark  : kCurrentMark));
    else if (realIndex == prv)
        glyph = charFromInt(cfg_getInt(isFav ? kPreviousFavMark : kPreviousMark));
    else if (realIndex == def)
        glyph = charFromInt(cfg_getInt(isFav ? kDefaultFavMark  : kDefaultMark));
    else if (isFav)
        glyph = charFromInt(cfg_getInt(kFavoriteMark));
    else
        glyph = @" ";  // alignment padding

    return [glyph stringByAppendingString:@" "];
}

// ── NSTableViewDataSource / Delegate ──────────────────────────────────────
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tv {
    return (NSInteger)self.visibleItems.count;
}

- (NSView *)tableView:(NSTableView *)tv viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    static NSString *const cellID = @"SMNameCell";
    NSTableCellView *cell = [tv makeViewWithIdentifier:cellID owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] init];
        cell.identifier = cellID;
        NSTextField *tf = [NSTextField labelWithString:@""];
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
        [cell addSubview:tf];
        cell.textField = tf;
        [NSLayoutConstraint activateConstraints:@[
            [tf.leadingAnchor  constraintEqualToAnchor:cell.leadingAnchor constant:4],
            [tf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
            [tf.centerYAnchor  constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    SMSessionItem *it = self.visibleItems[row];
    NSInteger realIndex = ss_indexOfName(it.name);
    NSString *prefix = [self markStringForItem:it withIndex:realIndex];
    cell.textField.stringValue = [prefix stringByAppendingString:it.name];
    return cell;
}

// Type-select: pressing 'w' jumps to first session whose name starts with 'w'.
- (NSString *)tableView:(NSTableView *)tv typeSelectStringForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.visibleItems.count) return nil;
    return self.visibleItems[row].name;
}

// ── NSComboBox data source ─────────────────────────────────────────────────
- (NSInteger)numberOfItemsInComboBox:(NSComboBox *)cb {
    return cfg_listCount(SMC_Filters);
}
- (id)comboBox:(NSComboBox *)cb objectValueForItemAtIndex:(NSInteger)i {
    return cfg_listItem(SMC_Filters, i) ?: @"";
}
- (void)comboBoxSelectionDidChange:(NSNotification *)n {
    [self performSelector:@selector(refreshTable) withObject:nil afterDelay:0];
}
- (void)controlTextDidChange:(NSNotification *)n {
    if (n.object == self.filterCombo) [self refreshTable];
}

// ── Button actions ─────────────────────────────────────────────────────────
- (void)onLoadClicked:(id)sender {
    SMSessionItem *it = [self selectedItem];
    if (!it) return;
    NSInteger idx = ss_indexOfName(it.name);
    if (idx < 0) return;
    // Persist current filter as a recent.
    NSString *filt = self.filterCombo.stringValue;
    if (filt.length) cfg_listMoveToTop(SMC_Filters, filt);
    sm_loadSessionWithOptions((SMSessionIndex)idx,
                              self.licCheck.state == NSControlStateValueOn,
                              self.lwcCheck.state == NSControlStateValueOn,
                              NO);
    [self refreshTable];
}

- (void)onPreviousClicked:(id)sender {
    sm_loadSession(SMSI_Previous);
    [self refreshTable];
}

- (void)onSaveClicked:(id)sender {
    sm_saveSession(SMSI_Current);
    [self refreshTable];
}

- (void)onNewClicked:(id)sender {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Create New Session";
    a.informativeText = @"Enter a name for the new session.";
    NSStackView *form = [[NSStackView alloc] init];
    form.orientation = NSUserInterfaceLayoutOrientationVertical;
    form.alignment = NSLayoutAttributeLeading;
    form.spacing = 6;

    NSTextField *name = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    name.placeholderString = @"New session name";
    [form addArrangedSubview:name];

    NSButton *empty   = [NSButton radioButtonWithTitle:@"As an empty session"               target:nil action:nil];
    NSButton *copyCur = [NSButton radioButtonWithTitle:@"As a copy of the current session"  target:nil action:nil];
    NSButton *copySel = [NSButton radioButtonWithTitle:@"As a copy of the selected session" target:nil action:nil];
    empty.state = NSControlStateValueOn;
    [form addArrangedSubview:empty];
    [form addArrangedSubview:copyCur];
    [form addArrangedSubview:copySel];

    form.frame = NSMakeRect(0, 0, 300, 110);
    a.accessoryView = form;
    [a addButtonWithTitle:@"OK"];
    [a addButtonWithTitle:@"Cancel"];

    NSModalResponse r = [a runModal];
    if (r != NSAlertFirstButtonReturn) return;

    NSString *trimmed = [name.stringValue stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;

    NSString *copyFrom = nil;
    if (copyCur.state == NSControlStateValueOn) {
        copyFrom = sm_sessionFilePath(SMSI_Current);
    } else if (copySel.state == NSControlStateValueOn) {
        SMSessionItem *it = [self selectedItem];
        copyFrom = it.filePath;
    }

    NSError *err = nil;
    if (!ss_create(trimmed, copyFrom, &err)) {
        [self showError:err.localizedDescription];
        return;
    }
    sm_readSessionDirectory(NO);
    [self refreshTable];

    // Select the newly created session.
    NSInteger newIdx = ss_indexOfName(trimmed);
    if (newIdx >= 0) {
        SMSessionItem *it = ss_at(newIdx);
        NSUInteger pos = [self.visibleItems indexOfObject:it];
        if (pos != NSNotFound)
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:pos]
                    byExtendingSelection:NO];
    }
}

- (void)onRenameClicked:(id)sender {
    SMSessionItem *it = [self selectedItem];
    if (!it) return;
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Rename Selected Session";
    a.informativeText = [NSString stringWithFormat:@"Renaming: %@", it.name];
    NSTextField *name = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    name.stringValue = it.name;
    a.accessoryView = name;
    [a addButtonWithTitle:@"OK"];
    [a addButtonWithTitle:@"Cancel"];

    NSModalResponse r = [a runModal];
    if (r != NSAlertFirstButtonReturn) return;
    NSString *trimmed = [name.stringValue stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;

    NSInteger idx = ss_indexOfName(it.name);
    if (idx < 0) return;
    sm_renameSession(idx, trimmed);
    sm_readSessionDirectory(NO);
    [self refreshTable];
}

- (void)onDeleteClicked:(id)sender {
    SMSessionItem *it = [self selectedItem];
    if (!it) return;
    // Disallow deleting the current or default — matches Win plugin.
    NSInteger idx = ss_indexOfName(it.name);
    if (idx == sm_currentIndex()) { [self showError:@"Cannot delete the current session."]; return; }
    if (idx == sm_defaultIndex()) { [self showError:@"Cannot delete the default session."]; return; }

    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Delete Selected Session";
    a.informativeText = [NSString stringWithFormat:
        @"Delete \"%@\"?\n\nThe session file will be deleted. The files it contained will NOT be deleted.",
        it.name];
    [a addButtonWithTitle:@"Delete"];
    [a addButtonWithTitle:@"Cancel"];

    NSModalResponse r = [a runModal];
    if (r != NSAlertFirstButtonReturn) return;

    NSError *err = nil;
    if (!ss_delete(it, &err)) {
        [self showError:err.localizedDescription];
        return;
    }
    if (cfg_isFavorite(it.name))
        cfg_listRemove(SMC_Favorites, it.name);
    sm_readSessionDirectory(NO);
    [self refreshTable];
}

- (void)onFavoriteClicked:(id)sender {
    SMSessionItem *it = [self selectedItem];
    if (!it) return;
    it.isFavorite = !it.isFavorite;
    if (it.isFavorite)
        cfg_listAdd(SMC_Favorites, it.name);
    else
        cfg_listRemove(SMC_Favorites, it.name);
    sm_updateFavorites(NO);
    [self.table reloadData];
}

- (void)onCloseClicked:(id)sender {
    [self.window orderOut:nil];
}

// ── Option toggles ────────────────────────────────────────────────────────
- (void)onLicToggled:(id)sender {
    BOOL on = self.licCheck.state == NSControlStateValueOn;
    cfg_setBool(kLoadIntoCurrent, on);
    if (on) {
        // Win parity: checking lic auto-enables lwc.
        self.lwcCheck.state = NSControlStateValueOn;
        cfg_setBool(kLoadWithoutClosing, YES);
    }
}
- (void)onLwcToggled:(id)sender {
    cfg_setBool(kLoadWithoutClosing, self.lwcCheck.state == NSControlStateValueOn);
}
- (void)onWildcardToggled:(id)sender {
    cfg_setBool(kUseFilterWildcards, self.wildcardCheck.state == NSControlStateValueOn);
    [self refreshTable];
}
- (void)onSortAlpha:(id)sender {
    self.sortAlphaRadio.state = NSControlStateValueOn;
    self.sortDateRadio.state  = NSControlStateValueOff;
    cfg_setInt(kSessionSortOrder, 1);
    sm_readSessionDirectory(NO);
    [self refreshTable];
}
- (void)onSortDate:(id)sender {
    self.sortAlphaRadio.state = NSControlStateValueOff;
    self.sortDateRadio.state  = NSControlStateValueOn;
    cfg_setInt(kSessionSortOrder, 2);
    sm_readSessionDirectory(NO);
    [self refreshTable];
}

// ── Window resize → persist size ──────────────────────────────────────────
- (void)windowDidResize:(NSNotification *)n {
    NSRect r = self.window.frame;
    cfg_setInt(kSessionsDialogWidth,  (NSInteger)r.size.width);
    cfg_setInt(kSessionsDialogHeight, (NSInteger)r.size.height);
}

// ── Error display ─────────────────────────────────────────────────────────
- (void)showError:(NSString *)message {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Session Manager";
    a.informativeText = message ?: @"Unknown error";
    a.alertStyle = NSAlertStyleWarning;
    [a runModal];
}

@end
