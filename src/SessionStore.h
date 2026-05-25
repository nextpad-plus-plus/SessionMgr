// SessionStore.h — the in-memory list of session files on disk.
//
// One SMSessionItem per session file in the sessions directory matching the
// configured extension. The list is rebuilt by ss_rescan() (called from
// sm_readSessionDirectory and after new/rename/delete). Items don't load
// the session contents — just metadata visible in the Sessions dialog.

#ifndef NEXTPAD_SESSIONMGR_SESSION_STORE_H
#define NEXTPAD_SESSIONMGR_SESSION_STORE_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SMSessionItem : NSObject
@property (nonatomic, copy)   NSString *name;        // basename without extension
@property (nonatomic, copy)   NSString *filePath;    // absolute, with extension
@property (nonatomic, strong) NSDate   *modified;    // file mtime; sort key
@property (nonatomic, assign) BOOL      isFavorite;  // cached from settings
@property (nonatomic, assign) BOOL      isVisible;   // matches current filter
@end

// ── Lifecycle ──────────────────────────────────────────────────────────────
void ss_init(void);             // call once at sm_init time
void ss_rescan(BOOL sortAlpha); // rebuild list from disk, sort, mark favorites

// ── Read ───────────────────────────────────────────────────────────────────
NSArray<SMSessionItem *> *ss_all(void);                       // copy of current list
SMSessionItem *_Nullable   ss_at(NSInteger index);             // index check inside
NSInteger                  ss_count(void);
NSInteger                  ss_indexOfName(NSString *name);     // -1 if not found

// Filter helpers (drive the Sessions dialog's listbox visibility).
void  ss_applyFilter(NSString *filter, BOOL useWildcards);
NSArray<SMSessionItem *> *ss_visible(void);

// ── Mutate (caller responsible for re-saving settings after) ──────────────
// Each function returns YES on success or sets *error and returns NO.
BOOL ss_create(NSString *name, NSString *_Nullable copyFromPath, NSError **error);
BOOL ss_rename(SMSessionItem *item, NSString *newName, NSError **error);
BOOL ss_delete(SMSessionItem *item, NSError **error);
BOOL ss_ensureDefaultExists(NSError **error);  // ensure Default.<ext> is present

// ── Path helpers ───────────────────────────────────────────────────────────
NSString *ss_sessionFilePathForName(NSString *name);  // joins dir + name + ext
BOOL      ss_nameIsValid(NSString *name);             // basic chars + length check

NS_ASSUME_NONNULL_END

#endif  // NEXTPAD_SESSIONMGR_SESSION_STORE_H
