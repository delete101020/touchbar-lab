// TouchBarPrivate.h
//
// Declarations for the private APIs used to show a Touch Bar system-wide (the same
// APIs MTMR and Pock use). Verified present on macOS 15.8 (Mac14,7) at runtime:
//   +[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:]
//   +[NSTouchBar presentSystemModalTouchBar:placement:systemTrayItemIdentifier:]
//   +[NSTouchBar dismissSystemModalTouchBar:]
//   +[NSTouchBar minimizeSystemModalTouchBar:]
//   +[NSTouchBarItem addSystemTrayItem:] / removeSystemTrayItem:
//   DFRElementSetControlStripPresenceForIdentifier, DFRSystemModalShowsCloseBoxWhenFrontMost
// Older macOS releases (10.12.2 - 10.13) used "...SystemModalFunctionBar..." names; those
// are tried as a fallback.
//
// Do not call the raw category methods directly: use the TBP* C functions below, which
// check availability at runtime and return NO (and log) instead of crashing.

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface NSTouchBar (TBPPrivateSystemModal)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)touchBar systemTrayItemIdentifier:(nullable NSTouchBarItemIdentifier)identifier;
+ (void)presentSystemModalTouchBar:(NSTouchBar *)touchBar placement:(long long)placement systemTrayItemIdentifier:(nullable NSTouchBarItemIdentifier)identifier;
+ (void)dismissSystemModalTouchBar:(NSTouchBar *)touchBar;
+ (void)minimizeSystemModalTouchBar:(NSTouchBar *)touchBar;
// Pre-10.14 names.
+ (void)presentSystemModalFunctionBar:(NSTouchBar *)touchBar systemTrayItemIdentifier:(nullable NSTouchBarItemIdentifier)identifier;
+ (void)presentSystemModalFunctionBar:(NSTouchBar *)touchBar placement:(long long)placement systemTrayItemIdentifier:(nullable NSTouchBarItemIdentifier)identifier;
+ (void)dismissSystemModalFunctionBar:(NSTouchBar *)touchBar;
+ (void)minimizeSystemModalFunctionBar:(NSTouchBar *)touchBar;
@end

@interface NSTouchBarItem (TBPPrivateSystemTray)
+ (void)addSystemTrayItem:(NSTouchBarItem *)item;
+ (void)removeSystemTrayItem:(NSTouchBarItem *)item;
@end

// DFRFoundation (weak-imported; NULL when unavailable).
extern void DFRElementSetControlStripPresenceForIdentifier(NSTouchBarItemIdentifier identifier, BOOL present) __attribute__((weak_import));
extern void DFRSystemModalShowsCloseBoxWhenFrontMost(BOOL shows) __attribute__((weak_import));

// MARK: - Guarded wrappers

/// YES if a present/dismiss pair (modern or legacy names) is available.
BOOL TBPCanPresentSystemModal(void);
/// YES if +addSystemTrayItem:/+removeSystemTrayItem: are available.
BOOL TBPCanUseSystemTray(void);
/// YES if DFRElementSetControlStripPresenceForIdentifier resolved.
BOOL TBPCanSetControlStripPresence(void);
/// YES if DFRSystemModalShowsCloseBoxWhenFrontMost resolved.
BOOL TBPCanSetCloseBox(void);

/// placement < 0 means "use the variant without a placement argument".
BOOL TBPPresentSystemModal(NSTouchBar *touchBar, long long placement, NSTouchBarItemIdentifier _Nullable trayIdentifier);
BOOL TBPDismissSystemModal(NSTouchBar *touchBar);
BOOL TBPMinimizeSystemModal(NSTouchBar *touchBar);
BOOL TBPAddSystemTrayItem(NSTouchBarItem *item);
BOOL TBPRemoveSystemTrayItem(NSTouchBarItem *item);
BOOL TBPSetControlStripPresence(NSTouchBarItemIdentifier identifier, BOOL present);
BOOL TBPSetShowsCloseBoxWhenFrontMost(BOOL shows);

/// Multi-line human-readable report of which private symbols resolved.
NSString *TBPAvailabilityReport(void);

NS_ASSUME_NONNULL_END
