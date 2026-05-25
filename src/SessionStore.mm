// SessionStore.mm — directory scan + new/rename/delete + filter logic.

#import "SessionStore.h"
#import "SettingsStore.h"
#import "SessionMgr.h"

@implementation SMSessionItem
- (NSString *)description {
    return [NSString stringWithFormat:@"<SMSessionItem name=%@ fav=%d vis=%d mtime=%@>",
            self.name, self.isFavorite, self.isVisible, self.modified];
}
@end

// Minimal empty-session contents in the macOS host's plist format. Written
// when the user creates a new empty session. The host's loader tolerates a
// dict with just `selectedIndex` + `tabs[]` and treats it as a no-tab session.
static NSData *emptySessionPlistData(void) {
    NSDictionary *empty = @{
        @"selectedIndex" : @0,
        @"tabs"          : @[],
    };
    return [NSPropertyListSerialization dataWithPropertyList:empty
                                                      format:NSPropertyListXMLFormat_v1_0
                                                     options:0
                                                       error:nil];
}

// ── State ──────────────────────────────────────────────────────────────────
static NSMutableArray<SMSessionItem *> *_items;       // full list, sorted
static NSString                         *_currentFilter;
static BOOL                              _useWildcards;

// ── Helpers ────────────────────────────────────────────────────────────────
NSString *ss_sessionFilePathForName(NSString *name) {
    NSString *dir = cfg_getString(kSessionDirectory);
    NSString *ext = cfg_getString(kSessionExtension);
    if (![dir hasSuffix:@"/"]) dir = [dir stringByAppendingString:@"/"];
    return [NSString stringWithFormat:@"%@%@%@", dir, name, ext];
}

BOOL ss_nameIsValid(NSString *name) {
    if (name.length == 0 || name.length > 100) return NO;
    // Disallow path separators, control chars, and the dot-prefix (so it
    // can't be hidden) — same posture as Finder + sane filesystems.
    static NSCharacterSet *forbidden;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *s = [[NSCharacterSet controlCharacterSet] mutableCopy];
        [s addCharactersInString:@"/\\:|<>*?\""];
        forbidden = s;
    });
    if ([name rangeOfCharacterFromSet:forbidden].location != NSNotFound) return NO;
    if ([name hasPrefix:@"."] || [name hasSuffix:@"."]) return NO;
    return YES;
}

// Filter match: wildcard (*, ?) vs prefix substring. Case-insensitive in
// both modes, matching the Windows plugin's documented behavior.
static BOOL wildcardMatch(NSString *pattern, NSString *candidate) {
    NSPredicate *p = [NSPredicate predicateWithFormat:@"SELF LIKE[c] %@", pattern];
    return [p evaluateWithObject:candidate];
}
static BOOL prefixMatchCI(NSString *prefix, NSString *candidate) {
    if (prefix.length == 0) return YES;
    if (prefix.length > candidate.length) return NO;
    return [candidate compare:prefix
                      options:(NSCaseInsensitiveSearch | NSAnchoredSearch)
                        range:NSMakeRange(0, prefix.length)] == NSOrderedSame;
}

// ── Lifecycle ──────────────────────────────────────────────────────────────
void ss_init(void) {
    _items = [NSMutableArray array];
    _currentFilter = @"*";
    _useWildcards = YES;
}

void ss_rescan(BOOL sortAlpha) {
    NSString *dir = cfg_getString(kSessionDirectory);
    NSString *ext = cfg_getString(kSessionExtension);
    NSFileManager *fm = [NSFileManager defaultManager];

    NSMutableArray<SMSessionItem *> *fresh = [NSMutableArray array];

    // Allow either trailing-slash or not; normalize once.
    if (dir.length == 0) {
        _items = fresh;
        return;
    }
    NSError *err = nil;
    NSArray<NSString *> *all = [fm contentsOfDirectoryAtPath:dir error:&err];
    if (!all) {
        NSLog(@"[SessionMgr] listing %@ failed: %@", dir, err.localizedDescription);
        _items = fresh;
        return;
    }
    for (NSString *leaf in all) {
        if (![leaf hasSuffix:ext]) continue;
        NSString *full = [dir stringByAppendingPathComponent:leaf];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:full isDirectory:&isDir] || isDir) continue;

        SMSessionItem *it = [SMSessionItem new];
        it.name       = [leaf substringToIndex:leaf.length - ext.length];
        it.filePath   = full;
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
        it.modified   = attrs[NSFileModificationDate] ?: [NSDate distantPast];
        it.isFavorite = cfg_isFavorite(it.name);
        it.isVisible  = YES;
        [fresh addObject:it];
    }
    // Sort. Date sort uses descending mtime, ties broken alpha (matches Win).
    if (sortAlpha) {
        [fresh sortUsingComparator:^NSComparisonResult(SMSessionItem *a, SMSessionItem *b) {
            return [a.name caseInsensitiveCompare:b.name];
        }];
    } else {
        [fresh sortUsingComparator:^NSComparisonResult(SMSessionItem *a, SMSessionItem *b) {
            NSComparisonResult r = [b.modified compare:a.modified];   // newest first
            if (r != NSOrderedSame) return r;
            return [a.name caseInsensitiveCompare:b.name];
        }];
    }
    _items = fresh;
    // Re-apply the current filter so isVisible reflects the latest data.
    ss_applyFilter(_currentFilter, _useWildcards);
}

// ── Read ───────────────────────────────────────────────────────────────────
NSArray<SMSessionItem *> *ss_all(void)        { return [_items copy]; }
SMSessionItem *ss_at(NSInteger index)         {
    return (index < 0 || index >= (NSInteger)_items.count) ? nil : _items[index];
}
NSInteger ss_count(void)                       { return (NSInteger)_items.count; }

NSInteger ss_indexOfName(NSString *name) {
    if (name.length == 0) return -1;
    for (NSUInteger i = 0; i < _items.count; ++i)
        if ([_items[i].name isEqualToString:name]) return (NSInteger)i;
    return -1;
}

void ss_applyFilter(NSString *filter, BOOL useWildcards) {
    _currentFilter = [filter copy] ?: @"*";
    _useWildcards = useWildcards;
    for (SMSessionItem *it in _items) {
        if (_useWildcards)
            it.isVisible = wildcardMatch(_currentFilter, it.name);
        else
            it.isVisible = prefixMatchCI(_currentFilter, it.name);
    }
}

NSArray<SMSessionItem *> *ss_visible(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (SMSessionItem *it in _items)
        if (it.isVisible) [out addObject:it];
    return out;
}

// ── Mutate ─────────────────────────────────────────────────────────────────
static NSError *errWith(NSString *msg) {
    return [NSError errorWithDomain:@"SessionMgr"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

BOOL ss_create(NSString *name, NSString *copyFromPath, NSError **error) {
    if (!ss_nameIsValid(name)) {
        if (error) *error = errWith(@"Invalid session name");
        return NO;
    }
    if (ss_indexOfName(name) >= 0) {
        if (error) *error = errWith(@"A session with that name already exists");
        return NO;
    }
    NSString *dest = ss_sessionFilePathForName(name);
    NSFileManager *fm = [NSFileManager defaultManager];

    if (copyFromPath.length && [fm fileExistsAtPath:copyFromPath]) {
        NSError *e = nil;
        if (![fm copyItemAtPath:copyFromPath toPath:dest error:&e]) {
            if (error) *error = e;
            return NO;
        }
    } else {
        NSData *blank = emptySessionPlistData();
        if (![blank writeToFile:dest options:NSDataWritingAtomic error:error])
            return NO;
    }
    return YES;
}

BOOL ss_rename(SMSessionItem *item, NSString *newName, NSError **error) {
    if (!item) {
        if (error) *error = errWith(@"No session selected");
        return NO;
    }
    if ([item.name isEqualToString:newName]) return YES;  // no-op
    if (!ss_nameIsValid(newName)) {
        if (error) *error = errWith(@"Invalid session name");
        return NO;
    }
    if (ss_indexOfName(newName) >= 0) {
        if (error) *error = errWith(@"A session with that name already exists");
        return NO;
    }
    NSString *dest = ss_sessionFilePathForName(newName);
    NSError *e = nil;
    if (![[NSFileManager defaultManager] moveItemAtPath:item.filePath toPath:dest error:&e]) {
        if (error) *error = e;
        return NO;
    }
    item.name = newName;
    item.filePath = dest;
    return YES;
}

BOOL ss_delete(SMSessionItem *item, NSError **error) {
    if (!item) {
        if (error) *error = errWith(@"No session selected");
        return NO;
    }
    NSError *e = nil;
    if (![[NSFileManager defaultManager] removeItemAtPath:item.filePath error:&e]) {
        if (error) *error = e;
        return NO;
    }
    [_items removeObject:item];
    return YES;
}

BOOL ss_ensureDefaultExists(NSError **error) {
    NSString *defName = cfg_getString(kDefaultSession);
    if (defName.length == 0) {
        defName = kDefaultSessionName;
        cfg_setString(kDefaultSession, defName);
    }
    NSString *defPath = ss_sessionFilePathForName(defName);
    if ([[NSFileManager defaultManager] fileExistsAtPath:defPath]) return YES;

    NSData *blank = emptySessionPlistData();
    if (![blank writeToFile:defPath options:NSDataWritingAtomic error:error])
        return NO;
    return YES;
}
