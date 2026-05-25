// SessionMgr.h — core API for the macOS SessionMgr port.
//
// Mirrors the namespace-`api`/`app_` shape of the Windows plugin so module
// boundaries line up. All strings are NSString (UTF-8 underneath). Indexes
// follow the Windows plugin's SI_CURRENT / SI_PREVIOUS / SI_DEFAULT virtual
// scheme so the P2P API surface stays consistent.

#ifndef NEXTPAD_SESSIONMGR_H
#define NEXTPAD_SESSIONMGR_H

#import <Foundation/Foundation.h>
#include "NppPluginInterfaceMac.h"

NS_ASSUME_NONNULL_BEGIN

// ── Plugin identity ─────────────────────────────────────────────────────────
extern NSString *const kPluginDisplayName;     // shown in Plugins menu
extern NSString *const kPluginModuleName;      // dylib leaf (no path)
extern NSString *const kPluginConfigDirName;   // "SessionMgr"
extern NSString *const kPluginVersion;         // "1.0.0"

// ── Virtual session indexes ────────────────────────────────────────────────
// Real indexes are 0..N-1 into the SessionStore array. Negative values are
// reserved for the three named virtual targets the API exposes.
typedef NS_ENUM(NSInteger, SMSessionIndex) {
    SMSI_None     = -1,
    SMSI_Current  = -2,
    SMSI_Previous = -3,
    SMSI_Default  = -4,
};

// Default session name (cannot be deleted; renameable).
extern NSString *const kDefaultSessionName;

// Mark glyphs (Unicode codepoints) shown to the left of names in the
// Sessions list. Configurable via settings; these are the defaults.
extern NSString *const kDefaultCurrentMark;     // ◊
extern NSString *const kDefaultCurrentFavMark;  // ◆
extern NSString *const kDefaultPreviousMark;    // ◦
extern NSString *const kDefaultPreviousFavMark; // •
extern NSString *const kDefaultDefaultMark;     // ▵
extern NSString *const kDefaultDefaultFavMark;  // ▴
extern NSString *const kDefaultFavoriteMark;    // ·

// ── Plugin-wide host handles, cached from setInfo() ───────────────────────
// Other modules read these directly; never reassigned after setInfo.
extern NppData gNppData;
extern intptr_t gNppHandle;  // == gNppData._nppHandle, for brevity

// Convenience: NPPM_* message send to the host.
NS_INLINE intptr_t sm_npp(uint32_t msg, uintptr_t w, intptr_t l) {
    return gNppData._sendMessage(gNppData._nppHandle, msg, w, l);
}

// ── Lifecycle (called from PluginEntry.mm) ─────────────────────────────────
void sm_onLoad(void);
void sm_onUnload(void);
void sm_init(NppData nppData);
void sm_onNotify(SCNotification *n);
intptr_t sm_msgProc(uint32_t msg, uintptr_t wParam, intptr_t lParam);

// ── Menu callbacks (used by PluginEntry FuncItem[]) ───────────────────────
void sm_cmdSessions(void);       // open Sessions dialog
void sm_cmdSettings(void);       // open Settings dialog
void sm_cmdSaveCurrent(void);    // save current session immediately
void sm_cmdLoadPrevious(void);   // load previous session
void sm_cmdHelp(void);           // open README in default browser
void sm_cmdAbout(void);          // about dialog
void sm_cmdLoadFavorite(NSInteger oneBasedIndex);  // 1..20

// ── Session list operations (back the Sessions dialog + P2P API) ──────────
void           sm_readSessionDirectory(BOOL firstLoad);  // rescan + rebuild list
void           sm_loadSession(SMSessionIndex si);
void           sm_loadSessionWithOptions(SMSessionIndex si, BOOL loadIntoCurrent,
                                          BOOL loadWithoutClosing, BOOL firstLoad);
void           sm_saveSession(SMSessionIndex si);
BOOL           sm_isValidSessionIndex(NSInteger si);
NSInteger      sm_sessionCount(void);
NSInteger      sm_sessionIndexForName(NSString *name);
NSInteger      sm_currentIndex(void);
NSInteger      sm_previousIndex(void);
NSInteger      sm_defaultIndex(void);
void           sm_setDefaultIndex(NSInteger si);
void           sm_resetPreviousIndex(void);
void           sm_renameSession(NSInteger si, NSString *newName);
NSString *_Nullable sm_sessionName(SMSessionIndex si);
NSString *_Nullable sm_sessionFilePath(SMSessionIndex si);
void           sm_updateFavorites(BOOL clearAll);

NS_ASSUME_NONNULL_END

#endif  // NEXTPAD_SESSIONMGR_H
