// SessionMgrApi.h — P2P API contract for SessionMgr (macOS port).
//
// Other plugins drive SessionMgr by sending NPPM_MSGTOPLUGIN to the host
// with wParam pointing to the plugin module name (L"SessionMgr.dll" on
// Windows; "SessionMgr.dylib" on this port) and lParam pointing to a
// SessionMgrApiData struct filled per the SMM_* contract below.
//
// Ported from Notepad++/SessionMgr by Michael Foster (GPL v3+). Kept
// wire-compatible with the Windows plugin where the underlying capability
// exists on macOS; SMM_CFG_* that reference global-properties settings
// return SM_INVARG on this port (feature deferred to a future version).
//
// IMPORTANT: This header intentionally has no Cocoa or Win32 includes so
// other plugins can ingest it portably.

#ifndef NEXTPAD_SESSIONMGR_API_H
#define NEXTPAD_SESSIONMGR_API_H

#include <stdint.h>

#ifndef MAX_PATH
#define MAX_PATH 260
#endif

// ── Result codes (iData return values) ──────────────────────────────────────
#define SM_NULL    0
#define SM_OK     -1
#define SM_BUSY   -2   // plugin not ready, or a session load is in progress
#define SM_ERROR  -3
#define SM_INVMSG -4   // unknown message
#define SM_INVARG -5   // bad argument (e.g. session name not found)

// ── Payload struct (lParam) ─────────────────────────────────────────────────
// `caller` is preserved for Windows wire-compat but not used by macOS.
// `wData` holds names/paths/values; UTF-16 on Windows, UTF-8 here.
struct SessionMgrApiData {
    long      message;          // one of the SMM_* codes
    const char *caller;         // ignored on macOS
    int       iData;            // input + output (depends on message)
    char      wData[MAX_PATH];  // input or output (UTF-8 on macOS)
};

// ── Setting identifiers (parallels the kPref* enum in SettingsStore) ───────
// IMPORTANT: keep this enum order stable — other plugins encode literal
// integers. Add new entries only at the end (before kSettingsCount).
enum SettingId {
    kAutomaticSave = 0,
    kAutomaticLoad,
    kLoadIntoCurrent,
    kLoadWithoutClosing,
    kShowInTitlebar,          // deferred on macOS (no host support yet)
    kShowInStatusbar,         // deferred on macOS
    kUseGlobalProperties,     // deferred on macOS
    kCleanGlobalProperties,   // deferred on macOS
    kUseContextMenu,          // deferred on macOS
    kBackupOnStartup,
    kSessionSaveDelay,        // seconds to wait after FILECLOSED before saving
    kSettingsSavePoll,        // seconds between settings.plist dirty-checks
    kSessionDirectory,        // string
    kSessionExtension,        // string (e.g. ".nextpad-session")
    kCurrentMark,             // unicode codepoint for current-session mark
    kCurrentFavMark,
    kPreviousMark,
    kPreviousFavMark,
    kDefaultMark,
    kDefaultFavMark,
    kFavoriteMark,
    kUseFilterWildcards,
    kSessionSortOrder,        // 1 = alpha, 2 = date
    kCurrentSession,          // string (name only)
    kPreviousSession,
    kDefaultSession,
    kMenuLabelMain,
    kMenuLabelSub1,
    kMenuLabelSub2,
    kMenuLabelSub3,
    kMenuLabelSub4,
    kMenuLabelSub5,
    kMenuLabelSub6,
    kSessionsDialogWidth,
    kSessionsDialogHeight,
    kSettingsDialogWidth,
    kSettingsDialogHeight,
    kDebugLogLevel,
    kDebugLogFile,
    kSettingsCount
};

// ── P2P messages (parallels Windows WM_APP+N) ──────────────────────────────
// macOS doesn't define WM_APP, so we pick a base that won't collide with
// NPPM_* (which are NPPMSG = 1024+1000 = 2024+). Using 0x8000 gives plenty
// of headroom on both sides.
#define SMM_BASE         0x8000

/** Load a session by name from the current sessions list.
    @pre  wData = session name (no path, no extension)
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY | SM_INVARG */
#define SMM_SES_LOAD     (SMM_BASE + 1)

/** Load the previous session.
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY */
#define SMM_SES_LOAD_PRV (SMM_BASE + 2)

/** Load the default session.
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY */
#define SMM_SES_LOAD_DEF (SMM_BASE + 3)

/** Save the current session.
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY */
#define SMM_SES_SAVE     (SMM_BASE + 4)

/** Get current session name (no path, no extension).
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY
    @post wData = name */
#define SMM_SES_GET_NAME (SMM_BASE + 5)

/** Get fully-qualified path of the current session file.
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY
    @post wData = path */
#define SMM_SES_GET_FQN  (SMM_BASE + 6)

/** Get integer value of a setting.
    @pre  iData    = SettingId
    @post iData    = SM_OK | SM_BUSY | SM_INVARG
    @post wData[0] = (low byte) value of setting (booleans 0/1; ints fit in a byte) */
#define SMM_CFG_GET_INT  (SMM_BASE + 7)

/** Set integer value of a setting.
    @pre  iData    = SettingId
    @pre  wData[0] = value to set
    @post iData    = SM_OK | SM_BUSY | SM_INVARG */
#define SMM_CFG_PUT_INT  (SMM_BASE + 8)

/** Get string value of a setting.
    @pre  iData = SettingId
    @post iData = SM_OK | SM_BUSY | SM_INVARG
    @post wData = value (UTF-8) */
#define SMM_CFG_GET_STR  (SMM_BASE + 9)

/** Set string value of a setting.
    @pre  iData = SettingId
    @pre  wData = value (UTF-8)
    @post iData = SM_OK | SM_BUSY | SM_INVARG | SM_ERROR */
#define SMM_CFG_PUT_STR  (SMM_BASE + 10)

/** Remove all favorites.
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY */
#define SMM_FAV_CLR      (SMM_BASE + 11)

/** Add or remove a session as a favorite.
    @pre  wData = session name (no path, no extension)
    @pre  iData = 0 (remove) | 1 (add)
    @post iData = SM_OK | SM_BUSY | SM_INVARG | SM_ERROR */
#define SMM_FAV_SET      (SMM_BASE + 12)

/** Remove all filters.
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY */
#define SMM_FIL_CLR      (SMM_BASE + 13)

/** Add a filter to the top of the list (moves it if already present).
    @pre  wData = filter
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY */
#define SMM_FIL_ADD      (SMM_BASE + 14)

/** Get the host's configuration directory (where plugins/Config lives).
    @pre  iData = SM_NULL
    @post iData = SM_OK | SM_BUSY | SM_ERROR
    @post wData = path (UTF-8) */
#define SMM_NPP_CFG_DIR  (SMM_BASE + 15)

#endif  // NEXTPAD_SESSIONMGR_API_H
