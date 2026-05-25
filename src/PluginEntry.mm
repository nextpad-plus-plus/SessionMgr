// PluginEntry.mm — the 6 C entry points the host imports.
//
// Mirrors the Windows DllMain.cpp shape: setInfo / getName / getFuncsArray /
// beNotified / messageProc / isUnicode. Aside from cb wiring, the heavy
// lifting lives in SessionMgr.mm.

#include "NppPluginInterfaceMac.h"
#include "Scintilla.h"
#import <Foundation/Foundation.h>

#import "SessionMgr.h"
#import "SettingsStore.h"

// ── FuncItem array ─────────────────────────────────────────────────────────
// Slot layout (mirrors the Windows plugin so order of operations is identical):
//   0: Sessions…
//   1: Settings…
//   2: Save current
//   3: Load previous
//   4: (separator)
//   5: Help
//   6: About
//   7: (separator before favorites — included only if any favorite exists)
//   8 … 27: up to 20 favorite slots
#define MNU_BASE_ITEMS 7      // slots 0..6 (Sessions/Settings/Save/LoadPrev/sep/Help/About)
#define MNU_MAX_FAVS  20
#define MNU_TOTAL    (MNU_BASE_ITEMS + 1 /*separator*/ + MNU_MAX_FAVS)

static FuncItem _items[MNU_TOTAL];
static int      _itemCount = MNU_BASE_ITEMS;  // filled in by setInfo()

// ── Favorite callbacks — 20 separate void(void) thunks ────────────────────
// FuncItem callbacks take no params, so a closure won't fit; we need one
// distinct function per slot. The shared body calls sm_cmdLoadFavorite(n).
#define DEFINE_FAV_CB(n) static void cbFav##n(void) { sm_cmdLoadFavorite(n); }
DEFINE_FAV_CB(1)  DEFINE_FAV_CB(2)  DEFINE_FAV_CB(3)  DEFINE_FAV_CB(4)
DEFINE_FAV_CB(5)  DEFINE_FAV_CB(6)  DEFINE_FAV_CB(7)  DEFINE_FAV_CB(8)
DEFINE_FAV_CB(9)  DEFINE_FAV_CB(10) DEFINE_FAV_CB(11) DEFINE_FAV_CB(12)
DEFINE_FAV_CB(13) DEFINE_FAV_CB(14) DEFINE_FAV_CB(15) DEFINE_FAV_CB(16)
DEFINE_FAV_CB(17) DEFINE_FAV_CB(18) DEFINE_FAV_CB(19) DEFINE_FAV_CB(20)
#undef DEFINE_FAV_CB

static PFUNCPLUGINCMD _favCbs[MNU_MAX_FAVS] = {
    cbFav1,  cbFav2,  cbFav3,  cbFav4,  cbFav5,
    cbFav6,  cbFav7,  cbFav8,  cbFav9,  cbFav10,
    cbFav11, cbFav12, cbFav13, cbFav14, cbFav15,
    cbFav16, cbFav17, cbFav18, cbFav19, cbFav20,
};

// ── Helpers ────────────────────────────────────────────────────────────────
static void copyItemName(FuncItem *fi, NSString *s) {
    memset(fi->_itemName, 0, NPP_MENU_ITEM_SIZE);
    if (!s) return;
    const char *utf8 = s.UTF8String ?: "";
    strlcpy(fi->_itemName, utf8, NPP_MENU_ITEM_SIZE);
}

static void buildFuncItems(void) {
    memset(_items, 0, sizeof _items);

    // Base 7 items.
    copyItemName(&_items[0], @"Sessions…");
    _items[0]._pFunc = sm_cmdSessions;
    copyItemName(&_items[1], @"Settings…");
    _items[1]._pFunc = sm_cmdSettings;
    copyItemName(&_items[2], @"Save current");
    _items[2]._pFunc = sm_cmdSaveCurrent;
    copyItemName(&_items[3], @"Load previous");
    _items[3]._pFunc = sm_cmdLoadPrevious;
    // Slot 4: separator (_pFunc == NULL, _itemName empty → host renders as separator)
    _items[4]._pFunc = NULL;
    copyItemName(&_items[5], @"Help");
    _items[5]._pFunc = sm_cmdHelp;
    copyItemName(&_items[6], @"About");
    _items[6]._pFunc = sm_cmdAbout;

    _itemCount = MNU_BASE_ITEMS;

    // Append favorites (if any). Read directly from settings — sm_init has
    // already run, so cfg_listAll() is valid.
    NSArray<NSString *> *favs = cfg_listAll(SMC_Favorites);
    if (favs.count == 0) return;

    // Separator before favorites (slot 7).
    _items[_itemCount]._pFunc = NULL;
    _itemCount++;

    NSUInteger n = MIN((NSUInteger)MNU_MAX_FAVS, favs.count);
    for (NSUInteger i = 0; i < n; ++i) {
        copyItemName(&_items[_itemCount], favs[i]);
        _items[_itemCount]._pFunc = _favCbs[i];
        _itemCount++;
    }
}

// ── C exports the host loads with dlsym ───────────────────────────────────
extern "C" NPP_EXPORT void setInfo(NppData data) {
    sm_onLoad();
    sm_init(data);
    buildFuncItems();
}

extern "C" NPP_EXPORT const char *getName(void) {
    // Static C string — host caches the pointer.
    return "Session Manager";
}

extern "C" NPP_EXPORT FuncItem *getFuncsArray(int *nbF) {
    if (nbF) *nbF = _itemCount;
    return _items;
}

extern "C" NPP_EXPORT void beNotified(SCNotification *n) {
    sm_onNotify(n);
}

extern "C" NPP_EXPORT intptr_t messageProc(uint32_t msg, uintptr_t wParam, intptr_t lParam) {
    return sm_msgProc(msg, wParam, lParam);
}

// isUnicode is a Win-only export (TCHAR-vs-WCHAR discriminator). Host
// doesn't probe for it. Omitted intentionally.
