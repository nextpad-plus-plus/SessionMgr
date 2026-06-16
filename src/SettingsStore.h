// SettingsStore.h — plugin-scoped settings backed by settings.plist.
//
// Single source of truth for all configuration: bools, ints, strings, plus
// two ordered string lists (favorites, filters). Other modules call cfg_*
// without touching plist directly.
//
// Settings live at:
//   <NPPM_GETPLUGINSCONFIGDIR>/SessionMgr/settings.plist
//   (e.g. ~/Library/Application Support/Nextpad++/plugins/Config/SessionMgr/settings.plist)
//
// Mutations set a dirty flag; a dispatch_source timer flushes to disk every
// kPrefSettingsSavePoll seconds (Win plugin had the same pattern, via
// notification-callback polling). Dirty-flush is cheap because writes are
// atomic via NSPropertyListSerialization.

#ifndef NEXTPAD_SESSIONMGR_SETTINGS_STORE_H
#define NEXTPAD_SESSIONMGR_SETTINGS_STORE_H

#import <Foundation/Foundation.h>
#include "SessionMgrApi.h"  // for SettingId enum

NS_ASSUME_NONNULL_BEGIN

// ── Lifecycle ──────────────────────────────────────────────────────────────
void cfg_load(NSString *configDirPath);   // call once at sm_init time
void cfg_saveIfDirty(void);                // periodic; also called at unload
void cfg_unload(void);                     // stop the poll timer + final flush

// ── Single-value accessors (Settings container) ───────────────────────────
// Param named `sid` because `id` is reserved in Objective-C++.
BOOL       cfg_getBool(SettingId sid);
NSInteger  cfg_getInt(SettingId sid);
NSString  *cfg_getString(SettingId sid);

void cfg_setBool(SettingId sid, BOOL value);
void cfg_setInt(SettingId sid, NSInteger value);
void cfg_setString(SettingId sid, NSString *value);

// ── List accessors (Favorites & Filters containers) ──────────────────────
typedef NS_ENUM(NSInteger, SMContainer) {
    SMC_Favorites = 0,
    SMC_Filters   = 1,
};

NSArray<NSString *> *cfg_listAll(SMContainer container);
NSString *_Nullable  cfg_listItem(SMContainer container, NSInteger index);
NSInteger            cfg_listCount(SMContainer container);
void                 cfg_listAdd(SMContainer container, NSString *value);   // append if absent
void                 cfg_listRemove(SMContainer container, NSString *value);
void                 cfg_listClear(SMContainer container);
void                 cfg_listMoveToTop(SMContainer container, NSString *value);
BOOL                 cfg_listContains(SMContainer container, NSString *value);

// ── Favorites convenience (used by the Sessions dialog) ──────────────────
BOOL cfg_isFavorite(NSString *sessionName);

// ── Application-specific helpers ─────────────────────────────────────────
BOOL cfg_setSessionDirectory(NSString *path);  // creates dir if missing; returns NO on failure
void cfg_setSessionExtension(NSString *ext);   // normalizes to start with "."
BOOL cfg_isSortAlpha(void);                     // true if sortOrder == 1 (default)

NS_ASSUME_NONNULL_END

#endif  // NEXTPAD_SESSIONMGR_SETTINGS_STORE_H
