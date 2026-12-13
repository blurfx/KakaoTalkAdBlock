// KakaoTalk for Mac shows its banner ad (an AdFit web view) in a strip pinned
// to the bottom of the main window. macOS offers no way for another process
// to hide or clip that view, so a borderless panel is kept directly above the
// main window, covering the strip. The strip is found and tracked through the
// Accessibility API.

#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <QuartzCore/QuartzCore.h>
#include <stdbool.h>

static NSString *const KTABBundleIdentifierPrefix = @"com.kakao.KakaoTalkMac";
static NSString *const KTABMainWindowIdentifier = @"Main Window";
static NSString *const KTABAccessibilitySettingsURL =
    @"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";

static const NSTimeInterval KTABPollInterval = 1.0;
static const NSTimeInterval KTABEventSettleDelay = 0.016;
static const NSTimeInterval KTABDragTrackingInterval = 1.0 / 120;
static const float KTABMessagingTimeout = 0.25;
static const CGFloat KTABMinimumAdHeight = 30;
static const CGFloat KTABFrameTolerance = 2;
static const int KTABAdSearchDepth = 4;

// Private, but used by most window managers to map an AX window to its
// CGWindowID. Weakly linked: a bounds lookup is used when it is missing.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *windowID)
    __attribute__((weak_import));

#pragma mark - Accessibility helpers

static id KTABCopyAttribute(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) != kAXErrorSuccess) {
        return nil;
    }
    return CFBridgingRelease(value);
}

static NSString *KTABStringAttribute(AXUIElementRef element, CFStringRef attribute) {
    id value = KTABCopyAttribute(element, attribute);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static NSArray *KTABArrayAttribute(AXUIElementRef element, CFStringRef attribute) {
    id value = KTABCopyAttribute(element, attribute);
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

static BOOL KTABFrame(AXUIElementRef element, CGRect *frame) {
    id value = KTABCopyAttribute(element, CFSTR("AXFrame"));
    if (value != nil && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID()) {
        return AXValueGetValue((__bridge AXValueRef)value, kAXValueTypeCGRect, frame);
    }
    id position = KTABCopyAttribute(element, kAXPositionAttribute);
    id size = KTABCopyAttribute(element, kAXSizeAttribute);
    if (position == nil || size == nil ||
        CFGetTypeID((__bridge CFTypeRef)position) != AXValueGetTypeID() ||
        CFGetTypeID((__bridge CFTypeRef)size) != AXValueGetTypeID()) {
        return NO;
    }
    return AXValueGetValue((__bridge AXValueRef)position, kAXValueTypeCGPoint, &frame->origin) &&
           AXValueGetValue((__bridge AXValueRef)size, kAXValueTypeCGSize, &frame->size);
}

static BOOL KTABIsAdTitle(NSString *title) {
    for (NSString *keyword in @[ @"광고", @"Advertisement", @"AdFit" ]) {
        if ([title rangeOfString:keyword options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

// The ad strip is either still empty (no ad loaded yet) or hosts the AdFit
// web view. Anything else is KakaoTalk's own UI and is left alone.
static BOOL KTABHostsAd(AXUIElementRef container) {
    NSArray *level = KTABArrayAttribute(container, kAXChildrenAttribute);
    if (level.count == 0) {
        return YES;
    }
    for (int depth = 0; depth < KTABAdSearchDepth && level.count > 0; depth++) {
        NSMutableArray *next = [NSMutableArray array];
        for (id child in level) {
            AXUIElementRef element = (__bridge AXUIElementRef)child;
            NSString *role = KTABStringAttribute(element, kAXRoleAttribute);
            if ([role isEqualToString:@"AXWebArea"]) {
                return KTABIsAdTitle(KTABStringAttribute(element, kAXDescriptionAttribute)) ||
                       KTABIsAdTitle(KTABStringAttribute(element, kAXTitleAttribute));
            }
            if ([role isEqualToString:(__bridge NSString *)kAXGroupRole] ||
                [role isEqualToString:(__bridge NSString *)kAXScrollAreaRole]) {
                [next addObjectsFromArray:KTABArrayAttribute(element, kAXChildrenAttribute)];
            }
        }
        level = next;
    }
    return NO;
}

// AX frames use top-left origin coordinates.
static BOOL KTABIsBottomStrip(CGRect frame, CGRect windowFrame) {
    return CGRectGetHeight(frame) >= KTABMinimumAdHeight &&
           CGRectGetHeight(frame) <= CGRectGetHeight(windowFrame) / 3 &&
           fabs(CGRectGetMinX(frame) - CGRectGetMinX(windowFrame)) <= KTABFrameTolerance &&
           fabs(CGRectGetWidth(frame) - CGRectGetWidth(windowFrame)) <= KTABFrameTolerance &&
           fabs(CGRectGetMaxY(frame) - CGRectGetMaxY(windowFrame)) <= KTABFrameTolerance;
}

static CGWindowID KTABWindowID(AXUIElementRef window, pid_t pid, CGRect frame) {
    CGWindowID windowID = 0;
    if (_AXUIElementGetWindow != NULL && _AXUIElementGetWindow(window, &windowID) == kAXErrorSuccess) {
        return windowID;
    }
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *info in windows) {
        CGRect bounds;
        if ([info[(__bridge id)kCGWindowOwnerPID] intValue] == pid &&
            [info[(__bridge id)kCGWindowLayer] intValue] == 0 &&
            CGRectMakeWithDictionaryRepresentation(
                (__bridge CFDictionaryRef)info[(__bridge id)kCGWindowBounds], &bounds) &&
            CGRectEqualToRect(CGRectIntegral(bounds), CGRectIntegral(frame))) {
            return [info[(__bridge id)kCGWindowNumber] unsignedIntValue];
        }
    }
    return 0;
}

// Reads the window server's bounds of a window that is ordered in on the
// current space; occlusion does not matter. While a window is dragged, these
// bounds are current but the owning app reports stale ones over AX.
static BOOL KTABOnScreenBounds(CGWindowID windowID, CGRect *bounds) {
    const void *ids[] = {(const void *)(uintptr_t)windowID};
    CFArrayRef windowIDs = CFArrayCreate(NULL, ids, 1, NULL);
    NSArray *descriptions = CFBridgingRelease(CGWindowListCreateDescriptionFromArray(windowIDs));
    CFRelease(windowIDs);
    NSDictionary *info = descriptions.firstObject;
    return [info[(__bridge id)kCGWindowIsOnscreen] boolValue] &&
           CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(__bridge id)kCGWindowBounds],
                                                  bounds);
}

static CGFloat KTABWindowCornerRadius(void) {
    NSOperatingSystemVersion tahoe = {26, 0, 0};
    return [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:tahoe] ? 16 : 10;
}

// KakaoTalk's list background, which it also leaves in the strip while no ad
// is loaded. The cover follows the system appearance, so it matches while
// KakaoTalk's theme does too.
static NSColor *KTABListBackgroundColor(NSAppearance *appearance) {
    NSAppearanceName name =
        [appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
    CGFloat white = [name isEqualToString:NSAppearanceNameDarkAqua] ? 0x22 / 255.0 : 1;
    return [NSColor colorWithSRGBRed:white green:white blue:white alpha:1];
}

#pragma mark - Cover

@interface KTABCoverView : NSView
@property(nonatomic, copy) void (^clickHandler)(void);
@end

@implementation KTABCoverView {
    CALayer *_rim;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        CGFloat radius = KTABWindowCornerRadius();
        CACornerMask bottomCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
        self.wantsLayer = YES;
        self.layer.cornerRadius = radius;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        // Layers of unflipped views have their origin at the bottom left.
        self.layer.maskedCorners = bottomCorners;
        self.layer.masksToBounds = YES;

        // Windows have a faint light rim along their edges, visible in dark
        // mode, which the cover hides; redraw it along the sides and bottom.
        _rim = [CALayer layer];
        _rim.cornerRadius = radius;
        _rim.cornerCurve = kCACornerCurveContinuous;
        _rim.maskedCorners = bottomCorners;
        _rim.borderWidth = 1;
        _rim.borderColor = [NSColor colorWithWhite:1 alpha:0.082].CGColor;
        [self.layer addSublayer:_rim];
        [self layoutRim];
        self.needsDisplay = YES;
    }
    return self;
}

- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self layoutRim];
}

- (void)layoutRim {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // A point taller than the view, so that its top edge is clipped away.
    _rim.frame = NSMakeRect(0, 0, NSWidth(self.bounds), NSHeight(self.bounds) + 1);
    [CATransaction commit];
}

- (BOOL)wantsUpdateLayer {
    return YES;
}

- (void)updateLayer {
    self.layer.backgroundColor = KTABListBackgroundColor(self.effectiveAppearance).CGColor;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    if (self.clickHandler != nil) {
        self.clickHandler();
    }
}

- (void)rightMouseDown:(NSEvent *)event {
    [self mouseDown:event];
}

- (void)otherMouseDown:(NSEvent *)event {
}

- (void)scrollWheel:(NSEvent *)event {
}

@end

@interface KTABCoverPanel : NSPanel
@end

@implementation KTABCoverPanel

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeMainWindow {
    return NO;
}

@end

static KTABCoverPanel *KTABCreateCover(void (^clickHandler)(void)) {
    KTABCoverPanel *panel =
        [[KTABCoverPanel alloc] initWithContentRect:NSMakeRect(0, 0, 1, 1)
                                          styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                            backing:NSBackingStoreBuffered
                                              defer:YES];
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = NO;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.animationBehavior = NSWindowAnimationBehaviorNone;
    panel.level = NSNormalWindowLevel;
    NSWindowCollectionBehavior behavior = NSWindowCollectionBehaviorManaged |
                                          NSWindowCollectionBehaviorIgnoresCycle |
                                          NSWindowCollectionBehaviorFullScreenAuxiliary;
    if (@available(macOS 13.0, *)) {
        behavior |= NSWindowCollectionBehaviorCanJoinAllApplications;
    }
    panel.collectionBehavior = behavior;

    KTABCoverView *view = [[KTABCoverView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    view.clickHandler = clickHandler;
    panel.contentView = view;
    return panel;
}

#pragma mark - Blocker

@interface KTABBlocker : NSObject
- (void)start;
- (void)stop;
- (void)handleNotification:(NSString *)notification element:(AXUIElementRef)element;
@end

static void KTABObserverCallback(AXObserverRef observer, AXUIElementRef element, CFStringRef notification,
                                 void *refcon) {
    [(__bridge KTABBlocker *)refcon handleNotification:(__bridge NSString *)notification element:element];
}

@implementation KTABBlocker {
    BOOL _running;
    BOOL _trusted;
    NSRunningApplication *_kakao;
    id _app;          // AXUIElementRef
    id _observer;     // AXObserverRef
    id _mainWindow;   // AXUIElementRef
    id _adContainer;  // AXUIElementRef
    CGWindowID _mainWindowID;
    // The ad strip's insets from the main window's left, right and bottom.
    BOOL _hasStrip;
    CGFloat _stripLeft;
    CGFloat _stripRight;
    CGFloat _stripBottom;
    CGFloat _stripHeight;
    KTABCoverPanel *_cover;
    CGWindowID _coveredWindowID;
    NSTimer *_timer;
    NSMutableArray *_notificationTokens;
    id _dragMonitor;
    NSTimer *_dragTimer;
    BOOL _updateScheduled;
    BOOL _needsReorder;
}

- (void)start {
    if (_running) {
        return;
    }
    _running = YES;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

    // Shows the system prompt once and adds the app to the Accessibility list.
    NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES};
    _trusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);

    __weak KTABBlocker *weakSelf = self;
    _notificationTokens = [NSMutableArray array];
    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    [_notificationTokens addObject:[workspaceCenter addObserverForName:NSWorkspaceDidLaunchApplicationNotification
                                                                object:nil
                                                                 queue:NSOperationQueue.mainQueue
                                                            usingBlock:^(NSNotification *note) {
                                                                [weakSelf applicationDidLaunch:note];
                                                            }]];
    [_notificationTokens addObject:[workspaceCenter addObserverForName:NSWorkspaceDidTerminateApplicationNotification
                                                                object:nil
                                                                 queue:NSOperationQueue.mainQueue
                                                            usingBlock:^(NSNotification *note) {
                                                                [weakSelf applicationDidTerminate:note];
                                                            }]];
    for (NSNotificationName name in @[
             NSWorkspaceDidActivateApplicationNotification, NSWorkspaceDidHideApplicationNotification,
             NSWorkspaceDidUnhideApplicationNotification, NSWorkspaceActiveSpaceDidChangeNotification
         ]) {
        [_notificationTokens addObject:[workspaceCenter addObserverForName:name
                                                                    object:nil
                                                                     queue:NSOperationQueue.mainQueue
                                                                usingBlock:^(NSNotification *note) {
                                                                    [weakSelf setNeedsReorder];
                                                                }]];
    }
    [_notificationTokens addObject:[NSNotificationCenter.defaultCenter
                                       addObserverForName:NSApplicationDidChangeScreenParametersNotification
                                                   object:nil
                                                    queue:NSOperationQueue.mainQueue
                                               usingBlock:^(NSNotification *note) {
                                                   [weakSelf setNeedsReorder];
                                               }]];

    _timer = [NSTimer timerWithTimeInterval:KTABPollInterval
                                     target:self
                                   selector:@selector(poll)
                                   userInfo:nil
                                    repeats:YES];
    _timer.tolerance = KTABPollInterval / 4;
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];

    _kakao = [self runningKakaoTalk];
    [self poll];
}

- (void)stop {
    if (!_running) {
        return;
    }
    _running = NO;
    [_timer invalidate];
    _timer = nil;
    for (id token in _notificationTokens) {
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:token];
        [NSNotificationCenter.defaultCenter removeObserver:token];
    }
    _notificationTokens = nil;
    [self detach];
    _kakao = nil;
    [_cover close];
    _cover = nil;
}

- (NSRunningApplication *)runningKakaoTalk {
    for (NSRunningApplication *application in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([self isKakaoTalk:application]) {
            return application;
        }
    }
    return nil;
}

- (BOOL)isKakaoTalk:(NSRunningApplication *)application {
    return [application.bundleIdentifier hasPrefix:KTABBundleIdentifierPrefix] && !application.terminated;
}

- (void)applicationDidLaunch:(NSNotification *)note {
    NSRunningApplication *application = note.userInfo[NSWorkspaceApplicationKey];
    if (_kakao == nil && [self isKakaoTalk:application]) {
        _kakao = application;
        [self poll];
    }
}

- (void)applicationDidTerminate:(NSNotification *)note {
    NSRunningApplication *application = note.userInfo[NSWorkspaceApplicationKey];
    if ([application isEqual:_kakao]) {
        [self detach];
        _kakao = [self runningKakaoTalk];
        [self poll];
    }
}

// Safety net for changes that raise no notification, e.g. KakaoTalk ordering
// its main window out on close, or the Accessibility permission changing.
- (void)poll {
    if (!_running) {
        return;
    }
    BOOL trusted = AXIsProcessTrusted();
    if (trusted != _trusted) {
        _trusted = trusted;
        [self detach];
        if (trusted && _kakao == nil) {
            _kakao = [self runningKakaoTalk];
        }
    }
    if (!_trusted || _kakao == nil) {
        [self hideCover];
        return;
    }
    if (_app == nil && ![self attach]) {
        // KakaoTalk may not answer right after launching; retry on the next poll.
        return;
    }
    _needsReorder = YES;
    [self updateValidatingStrip:YES];
}

- (BOOL)attach {
    pid_t pid = _kakao.processIdentifier;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, KTABMessagingTimeout);
    AXObserverRef observer = NULL;
    if (AXObserverCreate(pid, KTABObserverCallback, &observer) != kAXErrorSuccess) {
        CFRelease(app);
        return NO;
    }
    NSArray *notifications = @[
        (__bridge NSString *)kAXWindowMovedNotification,
        (__bridge NSString *)kAXWindowResizedNotification,
        (__bridge NSString *)kAXWindowCreatedNotification,
        (__bridge NSString *)kAXWindowMiniaturizedNotification,
        (__bridge NSString *)kAXWindowDeminiaturizedNotification,
        (__bridge NSString *)kAXFocusedWindowChangedNotification,
        (__bridge NSString *)kAXMainWindowChangedNotification,
        (__bridge NSString *)kAXApplicationActivatedNotification,
        (__bridge NSString *)kAXApplicationHiddenNotification,
        (__bridge NSString *)kAXApplicationShownNotification,
    ];
    for (NSString *notification in notifications) {
        AXError error =
            AXObserverAddNotification(observer, app, (__bridge CFStringRef)notification, (__bridge void *)self);
        if (error != kAXErrorSuccess && error != kAXErrorNotificationAlreadyRegistered &&
            error != kAXErrorNotificationUnsupported) {
            CFRelease(observer);
            CFRelease(app);
            return NO;
        }
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopCommonModes);
    _app = CFBridgingRelease(app);
    _observer = CFBridgingRelease(observer);

    // KakaoTalk reports a dragged window's position late, so drags are
    // followed through the window server.
    __weak KTABBlocker *weakSelf = self;
    _dragMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDragged
                                                          handler:^(NSEvent *event) {
                                                              [weakSelf mouseDragged];
                                                          }];
    return YES;
}

- (void)detach {
    if (_dragMonitor != nil) {
        [NSEvent removeMonitor:_dragMonitor];
        _dragMonitor = nil;
    }
    [_dragTimer invalidate];
    _dragTimer = nil;
    [self forgetMainWindow];
    if (_observer != nil) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource((__bridge AXObserverRef)_observer),
                              kCFRunLoopCommonModes);
    }
    _observer = nil;
    _app = nil;
    [self hideCover];
}

- (void)forgetMainWindow {
    if (_mainWindow != nil && _observer != nil) {
        AXObserverRemoveNotification((__bridge AXObserverRef)_observer, (__bridge AXUIElementRef)_mainWindow,
                                     kAXUIElementDestroyedNotification);
    }
    _mainWindow = nil;
    _mainWindowID = 0;
    _adContainer = nil;
    _hasStrip = NO;
}

- (void)handleNotification:(NSString *)notification element:(AXUIElementRef)element {
    if ([notification isEqualToString:(__bridge NSString *)kAXWindowMovedNotification] ||
        [notification isEqualToString:(__bridge NSString *)kAXWindowResizedNotification]) {
        if (_mainWindow != nil && CFEqual(element, (__bridge AXUIElementRef)_mainWindow)) {
            [self mainWindowDidMove];
        }
        return;
    }
    if ([notification isEqualToString:(__bridge NSString *)kAXUIElementDestroyedNotification]) {
        [self forgetMainWindow];
    }
    [self setNeedsReorder];
}

// The window server moves a dragged window before KakaoTalk reports it, and
// before this process sees the drag event, so it is polled until the mouse
// button is released.
- (void)mouseDragged {
    if (!_kakao.active || !_hasStrip || _dragTimer != nil) {
        return;
    }
    _dragTimer = [NSTimer timerWithTimeInterval:KTABDragTrackingInterval
                                         target:self
                                       selector:@selector(followDrag)
                                       userInfo:nil
                                        repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_dragTimer forMode:NSRunLoopCommonModes];
    [self followDrag];
}

- (void)followDrag {
    if ((NSEvent.pressedMouseButtons & 1) == 0) {
        [_dragTimer invalidate];
        _dragTimer = nil;
    }
    [self followMainWindow];
}

- (void)mainWindowDidMove {
    CGRect frame;
    if (KTABFrame((__bridge AXUIElementRef)_mainWindow, &frame)) {
        [self coverMainWindowWithFrame:frame];
    } else {
        [self followMainWindow];
    }
}

// KakaoTalk applies its own moves, e.g. zooming, before the window server
// shows them, so its frame is used unless the window is being dragged.
- (void)coverMainWindowWithFrame:(CGRect)windowFrame {
    CGRect bounds;
    if (!_hasStrip || _mainWindowID == 0 || !KTABOnScreenBounds(_mainWindowID, &bounds)) {
        [self hideCover];
        return;
    }
    if ((NSEvent.pressedMouseButtons & 1) == 0) {
        bounds = windowFrame;
    }
    [self coverStripOfWindowFrame:bounds];
}

- (void)setNeedsReorder {
    _needsReorder = YES;
    if (_updateScheduled || _app == nil) {
        return;
    }
    _updateScheduled = YES;
    __weak KTABBlocker *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(KTABEventSettleDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       [weakSelf updateValidatingStrip:NO];
                   });
}

- (AXUIElementRef)findMainWindow {
    if (_mainWindow != nil) {
        return (__bridge AXUIElementRef)_mainWindow;
    }
    // Only lists windows on the current space.
    for (id window in KTABArrayAttribute((__bridge AXUIElementRef)_app, kAXWindowsAttribute)) {
        AXUIElementRef element = (__bridge AXUIElementRef)window;
        if ([KTABStringAttribute(element, kAXIdentifierAttribute) isEqualToString:KTABMainWindowIdentifier]) {
            _mainWindow = window;
            AXObserverAddNotification((__bridge AXObserverRef)_observer, element, kAXUIElementDestroyedNotification,
                                      (__bridge void *)self);
            return element;
        }
    }
    return NULL;
}

- (AXUIElementRef)findAdContainerInWindow:(AXUIElementRef)window frame:(CGRect)windowFrame {
    for (id child in KTABArrayAttribute(window, kAXChildrenAttribute)) {
        AXUIElementRef element = (__bridge AXUIElementRef)child;
        CGRect frame;
        if ([KTABStringAttribute(element, kAXRoleAttribute) isEqualToString:(__bridge NSString *)kAXGroupRole] &&
            KTABFrame(element, &frame) && KTABIsBottomStrip(frame, windowFrame) && KTABHostsAd(element)) {
            _adContainer = child;
            return element;
        }
    }
    return NULL;
}

// Validating re-checks that a known strip still sits at the bottom of the
// window; otherwise it is trusted until KakaoTalk drops it.
- (void)updateValidatingStrip:(BOOL)validate {
    _updateScheduled = NO;
    if (_app == nil || _kakao.hidden) {
        [self hideCover];
        return;
    }

    AXUIElementRef window = [self findMainWindow];
    CGRect windowFrame;
    if (window != NULL && !KTABFrame(window, &windowFrame)) {
        [self forgetMainWindow];
        window = [self findMainWindow];
        if (window != NULL && !KTABFrame(window, &windowFrame)) {
            window = NULL;
        }
    }
    // Minimized windows are not on screen, which is checked when placing.
    if (window == NULL) {
        [self hideCover];
        return;
    }

    AXUIElementRef container = (__bridge AXUIElementRef)_adContainer;
    CGRect frame;
    if (container != NULL &&
        (!KTABFrame(container, &frame) || (validate && !KTABIsBottomStrip(frame, windowFrame)))) {
        container = NULL;
    }
    if (container == NULL) {
        container = [self findAdContainerInWindow:window frame:windowFrame];
        if (container != NULL && !KTABFrame(container, &frame)) {
            container = NULL;
        }
    }
    if (container == NULL) {
        _adContainer = nil;
        _hasStrip = NO;
        [self hideCover];
        return;
    }

    // Kept relative to the window, so that the cover can follow the window
    // server's bounds of the window without asking KakaoTalk.
    _stripLeft = CGRectGetMinX(frame) - CGRectGetMinX(windowFrame);
    _stripRight = CGRectGetMaxX(windowFrame) - CGRectGetMaxX(frame);
    _stripBottom = CGRectGetMaxY(windowFrame) - CGRectGetMaxY(frame);
    _stripHeight = CGRectGetHeight(frame);
    _hasStrip = YES;
    if (_mainWindowID == 0) {
        _mainWindowID = KTABWindowID(window, _kakao.processIdentifier, windowFrame);
    }
    [self coverMainWindowWithFrame:windowFrame];
}

// Places the cover from the window server's bounds alone: cheap enough to
// run for every frame of a window drag.
- (void)followMainWindow {
    CGRect bounds;
    if (!_hasStrip || _mainWindowID == 0 || !KTABOnScreenBounds(_mainWindowID, &bounds)) {
        [self hideCover];
        return;
    }
    [self coverStripOfWindowFrame:bounds];
}

- (void)coverStripOfWindowFrame:(CGRect)windowFrame {
    CGRect strip = CGRectMake(CGRectGetMinX(windowFrame) + _stripLeft,
                              CGRectGetMaxY(windowFrame) - _stripBottom - _stripHeight,
                              CGRectGetWidth(windowFrame) - _stripLeft - _stripRight, _stripHeight);
    [self showCoverWithFrame:strip aboveWindow:_mainWindowID];
}

// Takes a frame in global top-left origin coordinates, as AX and the window
// server use.
- (void)showCoverWithFrame:(CGRect)axFrame aboveWindow:(CGWindowID)windowID {
    NSScreen *primaryScreen = NSScreen.screens.firstObject;
    if (primaryScreen == nil) {
        [self hideCover];
        return;
    }
    // Global coordinates start at the top left of the primary screen, Cocoa's
    // at its bottom left.
    NSRect frame = NSMakeRect(CGRectGetMinX(axFrame), NSMaxY(primaryScreen.frame) - CGRectGetMaxY(axFrame),
                              CGRectGetWidth(axFrame), CGRectGetHeight(axFrame));
    if (_cover == nil) {
        __weak KTABBlocker *weakSelf = self;
        _cover = KTABCreateCover(^{
            [weakSelf focusKakaoTalk];
        });
    }
    if (!NSEqualRects(_cover.frame, frame)) {
        [_cover setFrame:frame display:YES];
    }
    // A cover left on another space would be ordered in there.
    if (_cover.visible && !_cover.onActiveSpace) {
        [_cover orderOut:nil];
    }
    if (_needsReorder || !_cover.visible || _coveredWindowID != windowID) {
        [_cover orderWindow:NSWindowAbove relativeTo:windowID];
        _coveredWindowID = windowID;
        _needsReorder = NO;
    }
}

- (void)hideCover {
    if (_cover.visible) {
        [_cover orderOut:nil];
    }
    _coveredWindowID = 0;
}

// Clicking the strip behaves like clicking KakaoTalk's window, and never
// reaches the ad.
- (void)focusKakaoTalk {
    if (_app == nil || _mainWindow == nil) {
        return;
    }
    AXUIElementSetAttributeValue((__bridge AXUIElementRef)_app, kAXFrontmostAttribute, kCFBooleanTrue);
    AXUIElementPerformAction((__bridge AXUIElementRef)_mainWindow, kAXRaiseAction);
    [self setNeedsReorder];
}

@end

#pragma mark - C interface

static KTABBlocker *KTABSharedBlocker;

static void KTABRunOnMainThread(dispatch_block_t block) {
    if (NSThread.isMainThread) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

void ktabStart(void) {
    KTABRunOnMainThread(^{
        if (KTABSharedBlocker == nil) {
            KTABSharedBlocker = [[KTABBlocker alloc] init];
        }
        [KTABSharedBlocker start];
    });
}

void ktabStop(void) {
    KTABRunOnMainThread(^{
        [KTABSharedBlocker stop];
    });
}

bool ktabIsAccessibilityTrusted(void) {
    return AXIsProcessTrusted();
}

void ktabOpenAccessibilitySettings(void) {
    KTABRunOnMainThread(^{
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:KTABAccessibilitySettingsURL]];
    });
}
