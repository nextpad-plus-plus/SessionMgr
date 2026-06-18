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

// ── Stale-path healing ──────────────────────────────────────────────────────
// A sessions path is "stale" when it points into a previous app config tree
// (~/.nextpad++ or ~/.notepad++). Those dot-folders were the old host config
// location; after the host moved its config dir, a sessionDirectory absolute
// path saved beforehand keeps SessionMgr reading/writing — and re-creating —
// the dead folder. Detect that so we can fall back to the current default.
static BOOL sm_pathIsStale(NSString *p) {
    if (![p isKindOfClass:[NSString class]] || p.length == 0) return NO;
    NSString *l = p.lowercaseString;
    return ([l rangeOfString:@"/.nextpad++/"].location != NSNotFound ||
            [l rangeOfString:@"/.notepad++/"].location != NSNotFound);
}

static NSString *sm_canonDir(NSString *p) {
    NSString *s = [p stringByStandardizingPath];
    while (s.length > 1 && [s hasSuffix:@"/"]) s = [s substringToIndex:s.length - 1];
    return s;
}

// Pick an unused "<path>.bak" / "<path>.bak-2" … name next to `candidate`.
static NSString *sm_uniquePath(NSString *candidate) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:candidate]) return candidate;
    NSString *dir  = [candidate stringByDeletingLastPathComponent];
    NSString *base = [candidate lastPathComponent];
    for (int i = 2; i < 10000; i++) {
        NSString *t = [dir stringByAppendingPathComponent:
                       [NSString stringWithFormat:@"%@-%d", base, i]];
        if (![fm fileExistsAtPath:t]) return t;
    }
    return candidate;
}

// One-time self-heal: if the stored sessionDirectory still points into an old
// app config tree, copy SessionMgr's own session files into the current default
// dir and drop the stored override (so the folder tracks the host config dir
// from then on). Conservative by design — operates ONLY inside SessionMgr's own
// directories, copies (never deletes the source), and backs up any existing
// destination file before a newer copy replaces it. Idempotent: once the
// override is cleared the path is no longer stale, so it does nothing on later
// launches. Touches no host files. Call after readFromDisk(), before any
// session I/O.
static void cfg_migrateStaleSessionDir(void) {
    id stored = _settings[kKeysForSettingId[kSessionDirectory]];
    if (![stored isKindOfClass:[NSString class]] || !sm_pathIsStale(stored))
        return;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *oldDir = stored;
    NSString *newDir = sm_defaultSessionsDir();
    NSString *ext    = cfg_getString(kSessionExtension);
    if (ext.length == 0) ext = @".nextpad-session";

    BOOL isDir = NO;
    if (![sm_canonDir(oldDir) isEqualToString:sm_canonDir(newDir)] &&
        [fm fileExistsAtPath:oldDir isDirectory:&isDir] && isDir) {

        [fm createDirectoryAtPath:newDir withIntermediateDirectories:YES
                       attributes:nil error:nil];

        for (NSString *name in ([fm contentsOfDirectoryAtPath:oldDir error:nil] ?: @[])) {
            if (![name hasSuffix:ext]) continue;          // only our own session files
            NSString *src = [oldDir stringByAppendingPathComponent:name];
            BOOL srcIsDir = NO;
            if (![fm fileExistsAtPath:src isDirectory:&srcIsDir] || srcIsDir) continue;

            NSString *dst = [newDir stringByAppendingPathComponent:name];
            if ([fm fileExistsAtPath:dst]) {
                if ([fm contentsEqualAtPath:src andPath:dst]) continue;  // identical → keep
                // The stored path means the plugin was actively using oldDir, so
                // its copy is the live one. Preserve the existing destination as
                // a ".bak" sidecar (won't match the session extension, so it
                // never shows up as a phantom session) before the live copy wins.
                [fm moveItemAtPath:dst
                            toPath:sm_uniquePath([dst stringByAppendingPathExtension:@"bak"])
                             error:nil];
            }
            [fm copyItemAtPath:src toPath:dst error:nil];
        }
    }

    // Drop the stale override so the sessions folder tracks the host config dir.
    _settings[kKeysForSettingId[kSessionDirectory]] = @"";
    _dirty = YES;
}

// ── Defaults ────────────────────────────────────────────────────────────────
// Built at first load when the plist is missing. Anything not listed here
// stays absent; cfg_getX() returns a zero-like fallback in that case.
static NSDictionary *defaultSettings(void) {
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
        kKeysForSettingId[kSessionDirectory]   : @"",   // empty = track the host plugin-config dir (resolved in cfg_getString)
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
    // Heal an install whose stored sessions folder still points into a previous
    // app config tree (~/.nextpad++ / ~/.notepad++): move our session files to
    // the current default and drop the override. Touches only our own files.
    cfg_migrateStaleSessionDir();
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
    NSString *s = [v isKindOfClass:[NSString class]] ? v : @"";
    // The sessions folder always tracks the host plugin-config dir unless the
    // user picked a real custom path. An empty value (the default) or a stale
    // previous-app dot-folder (~/.nextpad++ / ~/.notepad++ left behind by a host
    // config-dir migration) resolves to the current default — so the plugin
    // never reads, writes, or re-creates the old folder. See
    // cfg_migrateStaleSessionDir(), which moves any leftover files over.
    if (sid == kSessionDirectory && (s.length == 0 || sm_pathIsStale(s)))
        return sm_defaultSessionsDir();
    return s;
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
    NSString *trimmed = [(path ?: @"") stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];

    // Empty, or a stale previous-app dot-folder, means "use the default": store
    // the sentinel (empty) so the sessions folder keeps tracking the host
    // plugin-config dir instead of being pinned to an absolute path that a
    // future host migration could strand. Still ensure the default dir exists.
    if (trimmed.length == 0 || sm_pathIsStale(trimmed)) {
        [[NSFileManager defaultManager] createDirectoryAtPath:sm_defaultSessionsDir()
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        cfg_setString(kSessionDirectory, @"");
        return YES;
    }

    // A real custom path: always store with a trailing slash so concatenations
    // are predictable.
    NSString *p = [trimmed hasSuffix:@"/"] ? trimmed : [trimmed stringByAppendingString:@"/"];

    NSError *err = nil;
    BOOL ok = [[NSFileManager defaultManager] createDirectoryAtPath:p
                                        withIntermediateDirectories:YES
                                                         attributes:nil
                                                              error:&err];
    if (!ok) {
        NSLog(@"[SessionMgr] setSessionDirectory failed for %@: %@",
              p, err.localizedDescription);
        return NO;
    }
    cfg_setString(kSessionDirectory, p);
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
