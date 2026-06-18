// SessionMgr.mm — core orchestration: lifecycle, notification handling,
// load/save flow, current/previous tracking, P2P API dispatch.
//
// Module boundaries:
//   - SettingsStore  (cfg_*)  : persistent settings.plist
//   - SessionStore   (ss_*)   : on-disk session files (.nextpad-session)
//   - SessionsWindow / SettingsWindow : NSWindowController dialogs
// SessionMgr.mm owns the timing/state-machine logic glue between them.

#import "SessionMgr.h"
#import "SessionStore.h"
#import "SettingsStore.h"
#import "SessionMgrApi.h"
#import "Scintilla.h"

#import <AppKit/AppKit.h>

// Forward-declare the window controllers; full headers needed only when
// actually opening a dialog (then we import below the @class).
@class SMSessionsWindowController;
@class SMSettingsWindowController;
#import "SessionsWindow.h"
#import "SettingsWindow.h"

// ── Plugin identity ────────────────────────────────────────────────────────
NSString *const kPluginDisplayName   = @"Session Manager";
NSString *const kPluginModuleName    = @"SessionMgr.dylib";
NSString *const kPluginConfigDirName = @"SessionMgr";
NSString *const kPluginVersion       = @"1.0.2";
NSString *const kDefaultSessionName  = @"Default";

NSString *const kDefaultCurrentMark     = @"◊"; // ◊
NSString *const kDefaultCurrentFavMark  = @"◆"; // ◆
NSString *const kDefaultPreviousMark    = @"◦"; // ◦
NSString *const kDefaultPreviousFavMark = @"•"; // •
NSString *const kDefaultDefaultMark     = @"▵"; // ▵
NSString *const kDefaultDefaultFavMark  = @"▴"; // ▴
NSString *const kDefaultFavoriteMark    = @"·"; // ·

NppData  gNppData;
intptr_t gNppHandle;

// IDM_* values (subset SessionMgr uses). Same numeric values as the Win NPP
// menuCmdID.h. Defined here instead of pulling that header so the plugin
// stays small.
#define IDM_FILE_CLOSEALL 41004

// ── Module state ───────────────────────────────────────────────────────────
static NSInteger _curIdx       = SMSI_None;
static NSInteger _prvIdx       = SMSI_None;
static NSInteger _defIdx       = SMSI_None;
static BOOL      _appReady     = NO;    // false until NPPN_READY
static BOOL      _sesLoading   = NO;    // true during a load — gates auto-save
static NSString *_cfgDirPath   = nil;
static SMSessionsWindowController *_sessionsWindow;
static SMSettingsWindowController *_settingsWindow;

// Cooperative timers (mirrors the Windows plugin's pattern of "set time_t,
// check elapsed in every notification callback"). We don't use a real timer
// because some triggers fire only from notifications anyway.
static time_t _shutdownTimer    = 0;    // arm on FILECLOSED, fire if no shutdown
static time_t _marginClickTimer = 0;    // arm on margin click, fire after 1s

// ── Forward decls ──────────────────────────────────────────────────────────
static void onNppReady(void);
static NSInteger normalizeIndex(SMSessionIndex si);
static void doBackupOnStartup(void);

// ── Config dir helpers ─────────────────────────────────────────────────────
// Returns "<NPPM_GETPLUGINSCONFIGDIR>/SessionMgr/" (created if missing).
// The host-reported config dir from NPPM_GETPLUGINSCONFIGDIR is the parent
// (".../plugins/Config/"); we tack on our subfolder.
static NSString *ensureConfigDir(void) {
    char buf[1024];
    memset(buf, 0, sizeof buf);
    sm_npp(NPPM_GETPLUGINSCONFIGDIR, sizeof buf, (intptr_t)buf);
    NSString *parent = (buf[0] != 0)
        ? [NSString stringWithUTF8String:buf]
        : [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
              NSUserDomainMask, YES).firstObject
              stringByAppendingPathComponent:@"Nextpad++/plugins/Config"];
    NSString *dir = [parent stringByAppendingPathComponent:kPluginConfigDirName];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [dir stringByAppendingString:@"/"];
}

// ── Lifecycle ──────────────────────────────────────────────────────────────
void sm_onLoad(void) {
    // Symmetric with the Windows DllMain DLL_PROCESS_ATTACH path. No real
    // work here — must wait for setInfo() to know the host handles.
    _appReady   = NO;
    _sesLoading = NO;
    _curIdx = _prvIdx = _defIdx = SMSI_None;
    _shutdownTimer = _marginClickTimer = 0;
}

void sm_onUnload(void) {
    _appReady = NO;
    cfg_unload();
    _sessionsWindow = nil;
    _settingsWindow = nil;
}

void sm_init(NppData nppData) {
    gNppData   = nppData;
    gNppHandle = (intptr_t)nppData._nppHandle;

    _cfgDirPath = ensureConfigDir();
    cfg_load(_cfgDirPath);
    ss_init();

    NSError *err = nil;
    if (!ss_ensureDefaultExists(&err))
        NSLog(@"[SessionMgr] could not create Default session file: %@", err.localizedDescription);

    sm_readSessionDirectory(YES);

    if (cfg_getBool(kBackupOnStartup))
        doBackupOnStartup();
}

// ── Notification handling ──────────────────────────────────────────────────
void sm_onNotify(SCNotification *n) {
    if (!n) return;
    unsigned int code = n->nmhdr.code;

    switch (code) {
        case NPPN_READY:
            onNppReady();
            break;

        case NPPN_SHUTDOWN:
            _appReady = NO;
            // Synchronous flush — cfg_saveIfDirty() uses dispatch_async which
            // races process exit and silently drops the write. cfg_unload()
            // uses dispatch_sync for the final write, then cancels the timer.
            cfg_unload();
            break;

        case NPPN_FILESAVED:
            if (_appReady && !_sesLoading && cfg_getBool(kAutomaticSave))
                sm_saveSession(SMSI_Current);
            break;

        case NPPN_LANGCHANGED:
            if (_appReady && !_sesLoading && cfg_getBool(kAutomaticSave))
                sm_saveSession(SMSI_Current);
            break;

        case NPPN_BUFFERACTIVATED:
            // Win plugin also refreshed title/status here; we defer those
            // features on macOS so there's nothing to do beyond noting it.
            break;

        // Host doesn't fire NPPN_FILEOPENED / NPPN_FILECLOSED today, so the
        // shutdown-detection timer below is mostly a future-proofing stub.

        // Scintilla notifications: margin clicks for bookmark/fold margins
        // trigger an auto-save with a 1-second debounce. The macOS host
        // forwards margin click events with the same field meanings as Win.
        case SCN_MARGINCLICK: {
            if (_appReady && !_sesLoading && cfg_getBool(kAutomaticSave)) {
                // NPP_BOOKMARK_MARGIN_ID = 1, NPP_FOLD_MARGIN_ID = 2 on Win.
                // The macOS host uses the same margin IDs.
                int m = n->margin;
                if (m == 1 || m == 2)
                    _marginClickTimer = time(NULL);
            }
            break;
        }
    }

    // Cooperative timer flushes — fire when their elapsed has passed.
    time_t now = time(NULL);
    if (_shutdownTimer > 0 && now - _shutdownTimer > cfg_getInt(kSessionSaveDelay)) {
        _shutdownTimer = 0;
        if (_appReady && !_sesLoading)
            sm_saveSession(SMSI_Current);
    }
    if (_marginClickTimer > 0 && now - _marginClickTimer >= 1) {
        _marginClickTimer = 0;
        if (_appReady && !_sesLoading)
            sm_saveSession(SMSI_Current);
    }
}

static void onNppReady(void) {
    _appReady = YES;
    if (cfg_getBool(kAutomaticLoad)) {
        // Restore previous-index marker first so the new-current logic below
        // is still able to report the prior previous for status display.
        NSString *prvName = cfg_getString(kPreviousSession);
        _prvIdx = ss_indexOfName(prvName);

        NSString *curName = cfg_getString(kCurrentSession);
        if (curName.length > 0) {
            NSInteger idx = ss_indexOfName(curName);
            if (idx >= 0)
                // On startup, lic=NO (we're not "loading into current" — we're
                // becoming current), lwc=YES (don't close files passed on the
                // command line that the host already opened). firstLoad=YES.
                sm_loadSessionWithOptions((SMSessionIndex)idx, NO, YES, YES);
        }
    }
}

// ── Session list ops ───────────────────────────────────────────────────────
void sm_readSessionDirectory(BOOL firstLoad) {
    // Remember what was current/previous so we can re-identify them in the
    // fresh list (file might have been renamed / deleted under us).
    NSString *prvCurName = (_curIdx >= 0) ? ss_at(_curIdx).name : cfg_getString(kCurrentSession);
    NSString *prvPrvName = (_prvIdx >= 0) ? ss_at(_prvIdx).name : cfg_getString(kPreviousSession);

    ss_rescan(cfg_isSortAlpha());

    NSString *defName = cfg_getString(kDefaultSession);
    _defIdx = ss_indexOfName(defName);

    if (firstLoad && !cfg_getBool(kAutomaticLoad)) {
        // First load without auto-load: previous becomes the prior current,
        // current becomes the default. Mirrors the Windows plugin behavior.
        _prvIdx = ss_indexOfName(prvCurName);
        cfg_setString(kPreviousSession, sm_sessionName(SMSI_Previous) ?: @"");
        _curIdx = _defIdx;
        cfg_setString(kCurrentSession, defName);
    } else {
        _curIdx = ss_indexOfName(prvCurName);
        _prvIdx = ss_indexOfName(prvPrvName);
    }
}

static NSInteger normalizeIndex(SMSessionIndex si) {
    switch (si) {
        case SMSI_Current:  return _curIdx;
        case SMSI_Previous: return _prvIdx;
        case SMSI_Default:  return _defIdx;
        case SMSI_None:     return -1;
        default:            return (NSInteger)si;
    }
}

void sm_loadSession(SMSessionIndex si) {
    sm_loadSessionWithOptions(si,
                              cfg_getBool(kLoadIntoCurrent),
                              cfg_getBool(kLoadWithoutClosing),
                              NO);
}

void sm_loadSessionWithOptions(SMSessionIndex si,
                                BOOL loadIntoCurrent,
                                BOOL loadWithoutClosing,
                                BOOL firstLoad) {
    if (!_appReady || _sesLoading) return;

    NSInteger real = normalizeIndex(si);
    if (real < 0 || real >= ss_count()) return;
    SMSessionItem *target = ss_at(real);
    if (!target) return;

    // Save the current session before swapping if we're not "loading into".
    if (!loadIntoCurrent && _curIdx >= 0 && !firstLoad) {
        if (cfg_getBool(kAutomaticSave))
            sm_saveSession(SMSI_Current);
        _prvIdx = _curIdx;
        cfg_setString(kPreviousSession, ss_at(_prvIdx).name ?: @"");
    }

    _sesLoading = YES;

    // Close everything first if so requested. The host action runs on the
    // main queue via NPPM_MENUCOMMAND → closeAllTabs:. We don't block on
    // it — NPPM_LOADSESSION immediately following will open the new tabs
    // and the host serializes those on the main thread anyway.
    if (!loadWithoutClosing)
        sm_npp(NPPM_MENUCOMMAND, 0, IDM_FILE_CLOSEALL);

    const char *path = target.filePath.UTF8String;
    sm_npp(NPPM_LOADSESSION, 0, (intptr_t)path);

    _sesLoading = NO;

    if (!loadIntoCurrent) {
        _curIdx = real;
        cfg_setString(kCurrentSession, target.name);
    }

    // Persist the swap immediately so a quick quit doesn't lose it.
    cfg_saveIfDirty();
}

void sm_saveSession(SMSessionIndex si) {
    if (!_appReady || _sesLoading) return;
    NSInteger real = normalizeIndex(si);
    if (real < 0 || real >= ss_count()) return;
    SMSessionItem *target = ss_at(real);
    if (!target) return;

    const char *path = target.filePath.UTF8String;
    sm_npp(NPPM_SAVECURRENTSESSION, 0, (intptr_t)path);
    _curIdx = real;
    // Update mtime so date-sorted view reorders correctly without a rescan.
    target.modified = [NSDate date];
}

BOOL      sm_isValidSessionIndex(NSInteger si) { return si >= 0 && si < ss_count(); }
NSInteger sm_sessionCount(void)                { return ss_count(); }
NSInteger sm_sessionIndexForName(NSString *n)  {
    NSInteger i = ss_indexOfName(n);
    return (i >= 0) ? i : _defIdx;
}
NSInteger sm_currentIndex(void)                { return _curIdx; }
NSInteger sm_previousIndex(void)               { return _prvIdx; }
NSInteger sm_defaultIndex(void)                { return _defIdx; }
void      sm_setDefaultIndex(NSInteger si)     {
    if (!sm_isValidSessionIndex(si)) return;
    _defIdx = si;
    cfg_setString(kDefaultSession, ss_at(si).name);
}

void sm_resetPreviousIndex(void) {
    _prvIdx = _defIdx;
    cfg_setString(kPreviousSession, cfg_getString(kDefaultSession));
}

void sm_renameSession(NSInteger si, NSString *newName) {
    if (!sm_isValidSessionIndex(si)) return;
    SMSessionItem *it = ss_at(si);
    NSString *oldName = it.name;
    NSError *err = nil;
    if (!ss_rename(it, newName, &err)) {
        NSLog(@"[SessionMgr] rename failed: %@", err.localizedDescription);
        return;
    }
    // Propagate to current/previous/default + favorites.
    if (si == _curIdx)  cfg_setString(kCurrentSession, newName);
    if (si == _prvIdx)  cfg_setString(kPreviousSession, newName);
    if (si == _defIdx)  cfg_setString(kDefaultSession, newName);
    if (cfg_isFavorite(oldName)) {
        cfg_listRemove(SMC_Favorites, oldName);
        cfg_listAdd(SMC_Favorites, newName);
    }
}

NSString *sm_sessionName(SMSessionIndex si) {
    NSInteger real = normalizeIndex(si);
    if (real < 0 || real >= ss_count()) return nil;
    return ss_at(real).name;
}

NSString *sm_sessionFilePath(SMSessionIndex si) {
    NSInteger real = normalizeIndex(si);
    if (real < 0 || real >= ss_count()) return nil;
    return ss_at(real).filePath;
}

void sm_updateFavorites(BOOL clearAll) {
    if (clearAll) {
        cfg_listClear(SMC_Favorites);
        for (SMSessionItem *it in ss_all()) it.isFavorite = NO;
        return;
    }
    // Rebuild the favorites container from current item flags.
    cfg_listClear(SMC_Favorites);
    for (SMSessionItem *it in ss_all())
        if (it.isFavorite) cfg_listAdd(SMC_Favorites, it.name);
}

// ── Menu command callbacks ─────────────────────────────────────────────────
void sm_cmdSessions(void) {
    // Always rescan before showing — the user may have created/deleted
    // session files outside the app.
    sm_readSessionDirectory(NO);
    if (!_sessionsWindow)
        _sessionsWindow = [[SMSessionsWindowController alloc] init];
    [_sessionsWindow showWindow:nil];
    [_sessionsWindow.window makeKeyAndOrderFront:nil];
}

void sm_cmdSettings(void) {
    if (!_settingsWindow)
        _settingsWindow = [[SMSettingsWindowController alloc] init];
    [_settingsWindow showWindow:nil];
    [_settingsWindow.window makeKeyAndOrderFront:nil];
}

void sm_cmdSaveCurrent(void) {
    sm_saveSession(SMSI_Current);
}

void sm_cmdLoadPrevious(void) {
    sm_loadSession(SMSI_Previous);
}

void sm_cmdHelp(void) {
    // README.md lives in the plugin's own folder, resolved via the host
    // (NPPM_GETPLUGINHOMEPATH) — never a hardcoded ~/.nextpad++ dot-folder.
    // Use NSWorkspace to open it via the user's default Markdown app (or QuickLook).
    char hbuf[1024]; memset(hbuf, 0, sizeof hbuf);
    sm_npp(NPPM_GETPLUGINHOMEPATH, sizeof hbuf, (intptr_t)hbuf);
    NSString *home = (hbuf[0] != 0)
        ? [NSString stringWithUTF8String:hbuf]
        : [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
              NSUserDomainMask, YES).firstObject
              stringByAppendingPathComponent:@"Nextpad++/plugins"];
    NSString *plugin = [home stringByAppendingPathComponent:@"SessionMgr/README.md"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:plugin]) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:plugin]];
        return;
    }
    // Fall back to the project page.
    [[NSWorkspace sharedWorkspace] openURL:
        [NSURL URLWithString:@"https://github.com/nextpad-plus-plus/SessionMgr"]];
}

void sm_cmdAbout(void) {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = [NSString stringWithFormat:@"%@ %@", kPluginDisplayName, kPluginVersion];
    a.informativeText =
        @"A plugin for Nextpad++.\n\n"
        @"macOS port of SessionMgr by Michael Foster.\n"
        @"Original: http://mfoster.com/npp/\n\n"
        @"Special thanks to:\n"
        @"  • Don Ho and team, for Notepad++\n"
        @"  • Michael Foster, for the original Windows plugin\n"
        @"  • Lee Thomason, for TinyXML2 (Windows version)\n"
        @"  • Users at the plugin forum, for testing and feedback";
    [a addButtonWithTitle:@"OK"];
    a.alertStyle = NSAlertStyleInformational;
    [a runModal];
}

void sm_cmdLoadFavorite(NSInteger oneBasedIndex) {
    NSArray<NSString *> *favs = cfg_listAll(SMC_Favorites);
    NSInteger zeroBased = oneBasedIndex - 1;
    if (zeroBased < 0 || zeroBased >= (NSInteger)favs.count) return;
    NSString *name = favs[zeroBased];
    NSInteger idx = ss_indexOfName(name);
    if (idx < 0) return;
    sm_loadSession((SMSessionIndex)idx);
}

// ── P2P API ────────────────────────────────────────────────────────────────
// Other plugins send NPPM_MSGTOPLUGIN(wParam=L"SessionMgr.dylib",
// lParam=&SessionMgrApiData). Returning 1 is the host's "consumed" convention.
intptr_t sm_msgProc(uint32_t msg, uintptr_t wParam, intptr_t lParam) {
    if (msg != NPPM_MSGTOPLUGIN) return 1;
    SessionMgrApiData *api = (SessionMgrApiData *)lParam;
    if (!api) return 1;

    if (!_appReady || _sesLoading) {
        api->iData = SM_BUSY;
        return 1;
    }

    auto writeWData = ^(NSString *s) {
        if (!s) { api->wData[0] = '\0'; return; }
        const char *utf8 = s.UTF8String ?: "";
        strlcpy(api->wData, utf8, sizeof api->wData);
    };
    auto readWData = ^NSString *(void) {
        api->wData[sizeof(api->wData) - 1] = '\0';  // belt-and-suspenders
        return [NSString stringWithUTF8String:api->wData] ?: @"";
    };

    switch (api->message) {
        case SMM_SES_LOAD: {
            NSInteger i = ss_indexOfName(readWData());
            if (i < 0) { api->iData = SM_INVARG; }
            else       { sm_loadSession((SMSessionIndex)i); api->iData = SM_OK; }
            break;
        }
        case SMM_SES_LOAD_PRV:
            sm_loadSession(SMSI_Previous);
            api->iData = SM_OK;
            break;
        case SMM_SES_LOAD_DEF:
            sm_loadSession(SMSI_Default);
            api->iData = SM_OK;
            break;
        case SMM_SES_SAVE:
            sm_saveSession(SMSI_Current);
            api->iData = SM_OK;
            break;
        case SMM_SES_GET_NAME:
            writeWData(sm_sessionName(SMSI_Current) ?: @"");
            api->iData = SM_OK;
            break;
        case SMM_SES_GET_FQN:
            writeWData(sm_sessionFilePath(SMSI_Current) ?: @"");
            api->iData = SM_OK;
            break;

        case SMM_CFG_GET_INT: {
            SettingId sid = (SettingId)api->iData;
            if (sid < 0 || sid >= kSettingsCount) { api->iData = SM_INVARG; break; }
            api->wData[0] = (char)cfg_getInt(sid);
            api->iData = SM_OK;
            break;
        }
        case SMM_CFG_PUT_INT: {
            SettingId sid = (SettingId)api->iData;
            if (sid < 0 || sid >= kSettingsCount) { api->iData = SM_INVARG; break; }
            cfg_setInt(sid, (NSInteger)api->wData[0]);
            api->iData = SM_OK;
            break;
        }
        case SMM_CFG_GET_STR: {
            SettingId sid = (SettingId)api->iData;
            if (sid < 0 || sid >= kSettingsCount) { api->iData = SM_INVARG; break; }
            writeWData(cfg_getString(sid));
            api->iData = SM_OK;
            break;
        }
        case SMM_CFG_PUT_STR: {
            SettingId sid = (SettingId)api->iData;
            if (sid < 0 || sid >= kSettingsCount) { api->iData = SM_INVARG; break; }
            NSString *val = readWData();
            if (sid == kSessionDirectory) {
                if (!cfg_setSessionDirectory(val)) { api->iData = SM_ERROR; break; }
                sm_readSessionDirectory(NO);
            } else if (sid == kSessionExtension) {
                cfg_setSessionExtension(val);
                sm_readSessionDirectory(NO);
            } else {
                cfg_setString(sid, val);
            }
            api->iData = SM_OK;
            break;
        }
        case SMM_FAV_CLR:
            sm_updateFavorites(YES);
            api->iData = SM_OK;
            break;
        case SMM_FAV_SET: {
            NSInteger i = ss_indexOfName(readWData());
            if (i < 0) { api->iData = SM_INVARG; break; }
            SMSessionItem *it = ss_at(i);
            it.isFavorite = (api->iData != 0);
            sm_updateFavorites(NO);
            api->iData = SM_OK;
            break;
        }
        case SMM_FIL_CLR:
            cfg_listClear(SMC_Filters);
            cfg_listAdd(SMC_Filters, @"*");
            api->iData = SM_OK;
            break;
        case SMM_FIL_ADD:
            cfg_listMoveToTop(SMC_Filters, readWData());
            api->iData = SM_OK;
            break;
        case SMM_NPP_CFG_DIR: {
            // Return NPP's plugin config dir (parent of ours).
            char buf[1024];
            memset(buf, 0, sizeof buf);
            sm_npp(NPPM_GETPLUGINSCONFIGDIR, sizeof buf, (intptr_t)buf);
            writeWData([NSString stringWithUTF8String:buf]);
            api->iData = (buf[0] != 0) ? SM_OK : SM_ERROR;
            break;
        }
        default:
            api->iData = SM_INVMSG;
            break;
    }
    return 1;
}

// ── Backup on startup ─────────────────────────────────────────────────────
static void doBackupOnStartup(void) {
    if (!_cfgDirPath) return;
    NSString *backupDir = [_cfgDirPath stringByAppendingPathComponent:@"backup"];
    NSString *backupSessions = [backupDir stringByAppendingPathComponent:@"sessions"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:backupSessions withIntermediateDirectories:YES attributes:nil error:nil];

    // settings.plist
    NSString *src = [_cfgDirPath stringByAppendingPathComponent:@"settings.plist"];
    if ([fm fileExistsAtPath:src]) {
        NSString *dst = [backupDir stringByAppendingPathComponent:@"settings.plist"];
        [fm removeItemAtPath:dst error:nil];
        [fm copyItemAtPath:src toPath:dst error:nil];
    }
    // All session files
    NSString *sesDir = cfg_getString(kSessionDirectory);
    NSError *err = nil;
    NSArray *leaves = [fm contentsOfDirectoryAtPath:sesDir error:&err];
    if (leaves) {
        for (NSString *leaf in leaves) {
            NSString *s = [sesDir stringByAppendingPathComponent:leaf];
            NSString *d = [backupSessions stringByAppendingPathComponent:leaf];
            [fm removeItemAtPath:d error:nil];
            [fm copyItemAtPath:s toPath:d error:nil];
        }
    }
}
