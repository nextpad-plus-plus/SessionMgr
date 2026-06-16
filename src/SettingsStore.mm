// SettingsStore.mm — settings.plist persistence.

#import "SettingsStore.h"
#import "SessionMgr.h"
#import <AppKit/AppKit.h>

// ── plist keys (UTF-8 strings stored in the .plist) ────────────────────────
// Stable identifiers; never rename without a migration path. Order in this
// table matches the SettingId enum, with the kAutomaticSave = 0 anchor.
static NSString *const kKeysForSettingId[kSettingsCount] = {
    [kAutomaticSave]         = @"autoSave",
    [kAutomaticLoad]         = @"autoLoad",
    [kLoadIntoCurrent]       = @"loadIntoCurrent",
    [kLoadWithoutClosing]    = @"loadWithoutClosing",
    [kShowInTitlebar]        = @"showInTitlebar",
    [kShowInStatusbar]       = @"showInStatusbar",
    [kUseGlobalProperties]   = @"useGlobalProperties",
    [kCleanGlobalProperties] = @"cleanGlobalProperties",
    [kUseContextMenu]        = @"useContextMenu",
    [kBackupOnStartup]       = @"backupOnStartup",
    [kSessionSaveDelay]      = @"sessionSaveDelay",
    [kSettingsSavePoll]      = @"settingsSavePoll",
    [kSessionDirectory]      = @"sessionDirectory",
    [kSessionExtension]      = @"sessionExtension",
    [kCurrentMark]           = @"currentMark",
    [kCurrentFavMark]        = @"currentFavMark",
    [kPreviousMark]          = @"previousMark",
    [kPreviousFavMark]       = @"previousFavMark",
    [kDefaultMark]           = @"defaultMark",
    [kDefaultFavMark]        = @"defaultFavMark",
    [kFavoriteMark]          = @"favoriteMark",
    [kUseFilterWildcards]    = @"useFilterWildcards",
    [kSessionSortOrder]      = @"sessionSortOrder",
    [kCurrentSession]        = @"currentSession",
    [kPreviousSession]       = @"previousSession",
    [kDefaultSession]        = @"defaultSession",
    [kMenuLabelMain]         = @"menuLabelMain",
    [kMenuLabelSub1]         = @"menuLabelSub1",
    [kMenuLabelSub2]         = @"menuLabelSub2",
    [kMenuLabelSub3]         = @"menuLabelSub3",
    [kMenuLabelSub4]         = @"menuLabelSub4",
    [kMenuLabelSub5]         = @"menuLabelSub5",
    [kMenuLabelSub6]         = @"menuLabelSub6",
    [kSessionsDialogWidth]   = @"sessionsDialogWidth",
    [kSessionsDialogHeight]  = @"sessionsDialogHeight",
    [kSettingsDialogWidth]   = @"settingsDialogWidth",
    [kSettingsDialogHeight]  = @"settingsDialogHeight",
    [kDebugLogLevel]         = @"debugLogLevel",
    [kDebugLogFile]          = @"debugLogFile",
};

static NSString *const kKeyFavorites = @"favorites";  // array of strings
static NSString *const kKeyFilters   = @"filters";    // array of strings

static NSString *keyFor(SettingId sid) {
    if (sid < 0 || sid >= kSettingsCount) return nil;
    return kKeysForSettingId[sid];
}

// ── In-memory state ────────────────────────────────────────────────────────
static NSMutableDictionary<NSString *, id> *_settings;
static NSMutableArray<NSString *>          *_favorites;
static NSMutableArray<NSString *>          *_filters;
static NSString                            *_plistPath;
static BOOL                                 _dirty;
static dispatch_source_t                    _pollTimer;
static dispatch_queue_t                     _ioQueue;

// Default sessions folder: <NPPM_GETPLUGINSCONFIGDIR>/SessionMgr/sessions/ with an
// Application-Support fallback (never a hardcoded ~/.nextpad++ dot-folder).
static NSString *sm_defaultSessionsDir(void) {
    char buf[1024] = {0};
    sm_npp(NPPM_GETPLUGINSCONFIGDIR, sizeof buf, (intptr_t)buf);
    NSString *parent = (buf[0] != 0)
        ? [NSString stringWithUTF8String:buf]
        : [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
              NSUserDomainMask, YES).firstObject
              stringByAppendingPathComponent:@"Nextpad++/plugins/Config"];
    return [parent stringByAppendingPathComponent:@"SessionMgr/sessions/"];
}

// ── Defaults ────────────────────────────────────────────────────────────────
// Built at first load when the plist is missing. Anything not listed here
// stays absent; cfg_getX() returns a zero-like fallback in that case.
static NSDictionary *defaultSettings(void) {
    NSString *defaultSessionsDir = sm_defaultSessionsDir();
    return @{
        kKeysForSettingId[kAutomaticSave]      : @YES,
        kKeysForSettingId[kAutomaticLoad]      : @NO,
        kKeysForSettingId[kLoadIntoCurrent]    : @NO,
        kKeysForSettingId[kLoadWithoutClosing] : @NO,
        kKeysForSettingId[kShowInTitlebar]     : @NO,
        kKeysForSettingId[kShowInStatusbar]    : @NO,
        kKeysForSettingId[kUseGlobalProperties]: @NO,
        kKeysForSettingId[kCleanGlobalProperties]: @NO,
        kKeysForSettingId[kUseContextMenu]     : @NO,
        kKeysForSettingId[kBackupOnStartup]    : @YES,
        kKeysForSettingId[kSessionSaveDelay]   : @3,
        kKeysForSettingId[kSettingsSavePoll]   : @2,
        kKeysForSettingId[kSessionDirectory]   : defaultSessionsDir,
        kKeysForSettingId[kSessionExtension]   : @".nextpad-session",
        kKeysForSettingId[kCurrentMark]        : @9674,    // ◊
        kKeysForSettingId[kCurrentFavMark]     : @9830,    // ◆
        kKeysForSettingId[kPreviousMark]       : @9702,    // ◦
        kKeysForSettingId[kPreviousFavMark]    : @8226,    // •
        kKeysForSettingId[kDefaultMark]        : @9653,    // ▵
        kKeysForSettingId[kDefaultFavMark]     : @9652,    // ▴
        kKeysForSettingId[kFavoriteMark]       : @183,     // ·
        kKeysForSettingId[kUseFilterWildcards] : @YES,
        kKeysForSettingId[kSessionSortOrder]   : @1,       // 1=alpha, 2=date
        kKeysForSettingId[kCurrentSession]     : @"",
        kKeysForSettingId[kPreviousSession]    : @"",
        kKeysForSettingId[kDefaultSession]     : kDefaultSessionName,
        kKeysForSettingId[kMenuLabelMain]      : @"Session Manager",
        kKeysForSettingId[kMenuLabelSub1]      : @"Sessions…",
        kKeysForSettingId[kMenuLabelSub2]      : @"Settings…",
        kKeysForSettingId[kMenuLabelSub3]      : @"Save current",
        kKeysForSettingId[kMenuLabelSub4]      : @"Load previous",
        kKeysForSettingId[kMenuLabelSub5]      : @"Help",
        kKeysForSettingId[kMenuLabelSub6]      : @"About",
        kKeysForSettingId[kSessionsDialogWidth]: @360,
        kKeysForSettingId[kSessionsDialogHeight]: @520,
        kKeysForSettingId[kSettingsDialogWidth]: @560,
        kKeysForSettingId[kSettingsDialogHeight]: @260,
        kKeysForSettingId[kDebugLogLevel]      : @0,
        kKeysForSettingId[kDebugLogFile]       : @"",
    };
}

// ── File I/O ────────────────────────────────────────────────────────────────
static void readFromDisk(void) {
    NSDictionary *defaults = defaultSettings();
    NSData *data = [NSData dataWithContentsOfFile:_plistPath];
    NSMutableDictionary *loaded = nil;
    if (data) {
        NSError *err = nil;
        id parsed = [NSPropertyListSerialization propertyListWithData:data
                                                              options:NSPropertyListMutableContainersAndLeaves
                                                               format:NULL
                                                                error:&err];
        if ([parsed isKindOfClass:[NSDictionary class]])
            loaded = [parsed mutableCopy];
        else if (err)
            NSLog(@"[SessionMgr] settings.plist parse error: %@", err.localizedDescription);
    }
    if (!loaded) loaded = [NSMutableDictionary dictionary];

    // Backfill any missing key with its default. Never override what the
    // user explicitly set, even if the value looks odd — they own the file.
    for (NSString *k in defaults)
        if (!loaded[k]) loaded[k] = defaults[k];

    NSArray *favs = loaded[kKeyFavorites];
    NSArray *fils = loaded[kKeyFilters];
    [loaded removeObjectForKey:kKeyFavorites];
    [loaded removeObjectForKey:kKeyFilters];

    _settings  = loaded;
    _favorites = [NSMutableArray arrayWithArray:
                  [favs isKindOfClass:[NSArray class]] ? favs : @[]];
    _filters   = [NSMutableArray arrayWithArray:
                  [fils isKindOfClass:[NSArray class]] ? fils : @[@"*"]];
    if (_filters.count == 0) [_filters addObject:@"*"];
}

static void writeToDisk_locked(void) {
    NSMutableDictionary *out = [_settings mutableCopy];
    out[kKeyFavorites] = [_favorites copy];
    out[kKeyFilters]   = [_filters copy];

    NSError *err = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:out
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:&err];
    if (!data) {
        NSLog(@"[SessionMgr] settings.plist encode error: %@", err.localizedDescription);
        return;
    }
    NSError *writeErr = nil;
    if (![data writeToFile:_plistPath options:NSDataWritingAtomic error:&writeErr])
        NSLog(@"[SessionMgr] settings.plist write error: %@", writeErr.localizedDescription);
}

static void startPollTimer(void) {
    if (_pollTimer) return;
    NSInteger pollSec = cfg_getInt(kSettingsSavePoll);
    if (pollSec < 1) pollSec = 2;
    _pollTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _ioQueue);
    dispatch_source_set_timer(_pollTimer,
                              dispatch_time(DISPATCH_TIME_NOW, pollSec * NSEC_PER_SEC),
                              pollSec * NSEC_PER_SEC,
                              500 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_pollTimer, ^{
        cfg_saveIfDirty();
    });
    dispatch_resume(_pollTimer);
}

// ── Public API ──────────────────────────────────────────────────────────────
void cfg_load(NSString *configDirPath) {
    _ioQueue = dispatch_queue_create("com.nextpad.sessionmgr.io", DISPATCH_QUEUE_SERIAL);
    _plistPath = [configDirPath stringByAppendingPathComponent:@"settings.plist"];
    readFromDisk();
    // Make sure the sessions directory exists (lazy-created on first need).
    NSString *sesDir = cfg_getString(kSessionDirectory);
    if (sesDir.length)
        [[NSFileManager defaultManager] createDirectoryAtPath:sesDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    startPollTimer();
}

void cfg_saveIfDirty(void) {
    if (!_dirty) return;
    _dirty = NO;
    // Snapshot on caller thread (typically main) so the dispatch_async sees
    // immutable copies; avoids the write racing with new mutations.
    dispatch_async(_ioQueue, ^{
        writeToDisk_locked();
    });
}

void cfg_unload(void) {
    if (_pollTimer) {
        dispatch_source_cancel(_pollTimer);
        _pollTimer = nil;
    }
    // Final flush synchronously so quit doesn't lose state.
    if (_dirty) {
        _dirty = NO;
        dispatch_sync(_ioQueue, ^{
            writeToDisk_locked();
        });
    }
}

BOOL cfg_getBool(SettingId sid) {
    NSString *k = keyFor(sid);
    if (!k) return NO;
    id v = _settings[k];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
}

NSInteger cfg_getInt(SettingId sid) {
    NSString *k = keyFor(sid);
    if (!k) return 0;
    id v = _settings[k];
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
}

NSString *cfg_getString(SettingId sid) {
    NSString *k = keyFor(sid);
    if (!k) return @"";
    id v = _settings[k];
    return [v isKindOfClass:[NSString class]] ? v : @"";
}

void cfg_setBool(SettingId sid, BOOL value) {
    NSString *k = keyFor(sid);
    if (!k) return;
    NSNumber *old = _settings[k];
    NSNumber *boxed = @(value);
    if ([old isEqual:boxed]) return;
    _settings[k] = boxed;
    _dirty = YES;
}

void cfg_setInt(SettingId sid, NSInteger value) {
    NSString *k = keyFor(sid);
    if (!k) return;
    NSNumber *old = _settings[k];
    NSNumber *boxed = @(value);
    if ([old isEqual:boxed]) return;
    _settings[k] = boxed;
    _dirty = YES;
}

void cfg_setString(SettingId sid, NSString *value) {
    NSString *k = keyFor(sid);
    if (!k) return;
    NSString *safe = value ?: @"";
    NSString *old = _settings[k];
    if ([old isEqualToString:safe]) return;
    _settings[k] = [safe copy];
    _dirty = YES;
}

// ── List accessors ─────────────────────────────────────────────────────────
static NSMutableArray<NSString *> *listFor(SMContainer c) {
    return (c == SMC_Favorites) ? _favorites : _filters;
}

NSArray<NSString *> *cfg_listAll(SMContainer container) {
    return [listFor(container) copy];
}

NSString *cfg_listItem(SMContainer container, NSInteger index) {
    NSMutableArray *list = listFor(container);
    if (index < 0 || index >= (NSInteger)list.count) return nil;
    return list[index];
}

NSInteger cfg_listCount(SMContainer container) {
    return (NSInteger)listFor(container).count;
}

void cfg_listAdd(SMContainer container, NSString *value) {
    if (!value.length) return;
    NSMutableArray *list = listFor(container);
    if ([list containsObject:value]) return;
    [list addObject:value];
    _dirty = YES;
}

void cfg_listRemove(SMContainer container, NSString *value) {
    NSMutableArray *list = listFor(container);
    NSUInteger idx = [list indexOfObject:value];
    if (idx == NSNotFound) return;
    [list removeObjectAtIndex:idx];
    _dirty = YES;
}

void cfg_listClear(SMContainer container) {
    NSMutableArray *list = listFor(container);
    if (list.count == 0) return;
    [list removeAllObjects];
    _dirty = YES;
}

void cfg_listMoveToTop(SMContainer container, NSString *value) {
    if (!value.length) return;
    NSMutableArray *list = listFor(container);
    [list removeObject:value];        // no-op if absent
    [list insertObject:value atIndex:0];
    _dirty = YES;
}

BOOL cfg_listContains(SMContainer container, NSString *value) {
    return [listFor(container) containsObject:value];
}

// ── Favorites convenience ────────────────────────────────────────────────
BOOL cfg_isFavorite(NSString *sessionName) {
    return cfg_listContains(SMC_Favorites, sessionName);
}

// ── App helpers ───────────────────────────────────────────────────────────
BOOL cfg_setSessionDirectory(NSString *path) {
    if (path.length == 0) {
        // Empty resets to the default.
        path = sm_defaultSessionsDir();
    }
    // Always store with trailing slash so concatenations are predictable.
    if (![path hasSuffix:@"/"]) path = [path stringByAppendingString:@"/"];

    NSError *err = nil;
    BOOL ok = [[NSFileManager defaultManager] createDirectoryAtPath:path
                                        withIntermediateDirectories:YES
                                                         attributes:nil
                                                              error:&err];
    if (!ok) {
        NSLog(@"[SessionMgr] setSessionDirectory failed for %@: %@",
              path, err.localizedDescription);
        return NO;
    }
    cfg_setString(kSessionDirectory, path);
    return YES;
}

void cfg_setSessionExtension(NSString *ext) {
    NSString *e = ext ?: @"";
    if (e.length && ![e hasPrefix:@"."]) e = [@"." stringByAppendingString:e];
    if (e.length == 0) e = @".nextpad-session";
    cfg_setString(kSessionExtension, e);
}

BOOL cfg_isSortAlpha(void) {
    return cfg_getInt(kSessionSortOrder) != 2;  // 1 = alpha (default), 2 = date
}
