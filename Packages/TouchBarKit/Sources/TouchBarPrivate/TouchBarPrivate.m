#import "TouchBarPrivate.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"

static void TBPLogMissing(NSString *what) {
    NSLog(@"[TouchBarPrivate] private API unavailable: %@ (ignored)", what);
}

static BOOL TBPHasClassSel(Class cls, SEL sel) {
    return cls != Nil && [cls respondsToSelector:sel];
}

BOOL TBPCanPresentSystemModal(void) {
    Class c = [NSTouchBar class];
    BOOL modern = (TBPHasClassSel(c, @selector(presentSystemModalTouchBar:systemTrayItemIdentifier:)) ||
                   TBPHasClassSel(c, @selector(presentSystemModalTouchBar:placement:systemTrayItemIdentifier:))) &&
                  TBPHasClassSel(c, @selector(dismissSystemModalTouchBar:));
    BOOL legacy = (TBPHasClassSel(c, @selector(presentSystemModalFunctionBar:systemTrayItemIdentifier:)) ||
                   TBPHasClassSel(c, @selector(presentSystemModalFunctionBar:placement:systemTrayItemIdentifier:))) &&
                  TBPHasClassSel(c, @selector(dismissSystemModalFunctionBar:));
    return modern || legacy;
}

BOOL TBPCanUseSystemTray(void) {
    Class c = [NSTouchBarItem class];
    return TBPHasClassSel(c, @selector(addSystemTrayItem:)) && TBPHasClassSel(c, @selector(removeSystemTrayItem:));
}

BOOL TBPCanSetControlStripPresence(void) {
    return &DFRElementSetControlStripPresenceForIdentifier != NULL;
}

BOOL TBPCanSetCloseBox(void) {
    return &DFRSystemModalShowsCloseBoxWhenFrontMost != NULL;
}

BOOL TBPPresentSystemModal(NSTouchBar *touchBar, long long placement, NSTouchBarItemIdentifier trayIdentifier) {
    Class c = [NSTouchBar class];
    if (placement >= 0) {
        if (TBPHasClassSel(c, @selector(presentSystemModalTouchBar:placement:systemTrayItemIdentifier:))) {
            [NSTouchBar presentSystemModalTouchBar:touchBar placement:placement systemTrayItemIdentifier:trayIdentifier];
            return YES;
        }
        if (TBPHasClassSel(c, @selector(presentSystemModalFunctionBar:placement:systemTrayItemIdentifier:))) {
            [NSTouchBar presentSystemModalFunctionBar:touchBar placement:placement systemTrayItemIdentifier:trayIdentifier];
            return YES;
        }
    }
    if (TBPHasClassSel(c, @selector(presentSystemModalTouchBar:systemTrayItemIdentifier:))) {
        [NSTouchBar presentSystemModalTouchBar:touchBar systemTrayItemIdentifier:trayIdentifier];
        return YES;
    }
    if (TBPHasClassSel(c, @selector(presentSystemModalFunctionBar:systemTrayItemIdentifier:))) {
        [NSTouchBar presentSystemModalFunctionBar:touchBar systemTrayItemIdentifier:trayIdentifier];
        return YES;
    }
    TBPLogMissing(@"+[NSTouchBar presentSystemModal{TouchBar,FunctionBar}:...]");
    return NO;
}

BOOL TBPDismissSystemModal(NSTouchBar *touchBar) {
    Class c = [NSTouchBar class];
    if (TBPHasClassSel(c, @selector(dismissSystemModalTouchBar:))) {
        [NSTouchBar dismissSystemModalTouchBar:touchBar];
        return YES;
    }
    if (TBPHasClassSel(c, @selector(dismissSystemModalFunctionBar:))) {
        [NSTouchBar dismissSystemModalFunctionBar:touchBar];
        return YES;
    }
    TBPLogMissing(@"+[NSTouchBar dismissSystemModal{TouchBar,FunctionBar}:]");
    return NO;
}

BOOL TBPMinimizeSystemModal(NSTouchBar *touchBar) {
    Class c = [NSTouchBar class];
    if (TBPHasClassSel(c, @selector(minimizeSystemModalTouchBar:))) {
        [NSTouchBar minimizeSystemModalTouchBar:touchBar];
        return YES;
    }
    if (TBPHasClassSel(c, @selector(minimizeSystemModalFunctionBar:))) {
        [NSTouchBar minimizeSystemModalFunctionBar:touchBar];
        return YES;
    }
    TBPLogMissing(@"+[NSTouchBar minimizeSystemModal{TouchBar,FunctionBar}:]");
    return NO;
}

BOOL TBPAddSystemTrayItem(NSTouchBarItem *item) {
    if (!TBPCanUseSystemTray()) { TBPLogMissing(@"+[NSTouchBarItem addSystemTrayItem:]"); return NO; }
    [NSTouchBarItem addSystemTrayItem:item];
    return YES;
}

BOOL TBPRemoveSystemTrayItem(NSTouchBarItem *item) {
    if (!TBPCanUseSystemTray()) { TBPLogMissing(@"+[NSTouchBarItem removeSystemTrayItem:]"); return NO; }
    [NSTouchBarItem removeSystemTrayItem:item];
    return YES;
}

BOOL TBPSetControlStripPresence(NSTouchBarItemIdentifier identifier, BOOL present) {
    if (!TBPCanSetControlStripPresence()) { TBPLogMissing(@"DFRElementSetControlStripPresenceForIdentifier"); return NO; }
    DFRElementSetControlStripPresenceForIdentifier(identifier, present);
    return YES;
}

BOOL TBPSetShowsCloseBoxWhenFrontMost(BOOL shows) {
    if (!TBPCanSetCloseBox()) { TBPLogMissing(@"DFRSystemModalShowsCloseBoxWhenFrontMost"); return NO; }
    DFRSystemModalShowsCloseBoxWhenFrontMost(shows);
    return YES;
}

NSString *TBPAvailabilityReport(void) {
    Class tb = [NSTouchBar class];
    Class ti = [NSTouchBarItem class];
    NSMutableString *s = [NSMutableString string];
#define SEL_LINE(cls, sel) [s appendFormat:@"  %@ +[%@ %@]\n", TBPHasClassSel(cls, @selector(sel)) ? @"ok     " : @"MISSING", NSStringFromClass(cls), NSStringFromSelector(@selector(sel))]
    SEL_LINE(tb, presentSystemModalTouchBar:systemTrayItemIdentifier:);
    SEL_LINE(tb, presentSystemModalTouchBar:placement:systemTrayItemIdentifier:);
    SEL_LINE(tb, dismissSystemModalTouchBar:);
    SEL_LINE(tb, minimizeSystemModalTouchBar:);
    // Legacy (<= 10.13) names: only used as a fallback; absent on modern macOS.
#define LEGACY_LINE(cls, sel) [s appendFormat:@"  %@ +[%@ %@] (legacy fallback)\n", TBPHasClassSel(cls, @selector(sel)) ? @"ok     " : @"absent ", NSStringFromClass(cls), NSStringFromSelector(@selector(sel))]
    LEGACY_LINE(tb, presentSystemModalFunctionBar:systemTrayItemIdentifier:);
    LEGACY_LINE(tb, dismissSystemModalFunctionBar:);
#undef LEGACY_LINE
    SEL_LINE(ti, addSystemTrayItem:);
    SEL_LINE(ti, removeSystemTrayItem:);
#undef SEL_LINE
    [s appendFormat:@"  %@ DFRElementSetControlStripPresenceForIdentifier\n", TBPCanSetControlStripPresence() ? @"ok     " : @"MISSING"];
    [s appendFormat:@"  %@ DFRSystemModalShowsCloseBoxWhenFrontMost", TBPCanSetCloseBox() ? @"ok     " : @"MISSING"];
    return s;
}

#pragma clang diagnostic pop
