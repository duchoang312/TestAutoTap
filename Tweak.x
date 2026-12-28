#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach_time.h>

// ===== TỌA ĐỘ CHO SẴN (đơn vị point, không phải pixel) =====
static const CGPoint kPresets[] = { {200, 400} };
static const NSTimeInterval kInterval = 0.5;   // giây giữa hai lần chạm
static const BOOL kLoop = YES;                 // NO = chạy một lượt rồi dừng

// ===== API riêng của UIKit =====
@interface UITouch (AT)
- (void)setWindow:(UIWindow *)w;
- (void)setView:(UIView *)v;
- (void)setTapCount:(NSUInteger)c;
- (void)setPhase:(UITouchPhase)p;
- (void)setTimestamp:(NSTimeInterval)t;
- (void)_setLocationInWindow:(CGPoint)p resetPrevious:(BOOL)r;
- (void)_setIsFirstTouchForView:(BOOL)f;
- (void)setGestureView:(UIView *)v;
- (void)_setHidEvent:(void *)e;
@end
@interface UIEvent (AT)
- (void)_clearTouches;
- (void)_addTouch:(UITouch *)t forDelayedDelivery:(BOOL)d;
- (void)_setHIDEvent:(void *)e;
@end
@interface UIApplication (AT)
- (UIEvent *)_touchesEvent;
@end

// ===== Tạo IOHIDEvent =====
typedef void *(*DigitizerFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
    double, double, double, double, double, Boolean, Boolean, uint32_t);
typedef void *(*FingerFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
    double, double, double, double, double, double, double, double, double, double, Boolean, Boolean, uint32_t);
typedef void (*SetIntFn)(void *, uint32_t, int);
typedef void (*AppendFn)(void *, void *, uint32_t);

static void *ATMakeHID(CGPoint p, BOOL down) {
    static DigitizerFn makeHand; static FingerFn makeFinger; static SetIntFn setInt; static AppendFn append;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        makeHand = (DigitizerFn)dlsym(h, "IOHIDEventCreateDigitizerEvent");
        makeFinger = (FingerFn)dlsym(h, "IOHIDEventCreateDigitizerFingerEventWithQuality");
        setInt = (SetIntFn)dlsym(h, "IOHIDEventSetIntegerValue");
        append = (AppendFn)dlsym(h, "IOHIDEventAppendEvent");
    });
    if (!makeHand || !makeFinger || !setInt || !append) return NULL;
    uint64_t now = mach_absolute_time();
    const uint32_t displayIntegrated = 0xB0019;
    void *hand = makeHand(kCFAllocatorDefault, now, 3, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, true, 0);
    setInt(hand, displayIntegrated, 1);
    void *finger = makeFinger(kCFAllocatorDefault, now, 1, 2, 3, p.x, p.y, 0, 0, 0, 5, 5, 1, 1, 1, down, down, 0);
    setInt(finger, displayIntegrated, 1);
    append(hand, finger, 0);
    CFRelease(finger);
    return hand;
}

static UIWindow *gOverlay;

static NSArray<UIWindow *> *ATWindows(void) {
    NSMutableArray *list = [NSMutableArray array];
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class])
            [list addObjectsFromArray:((UIWindowScene *)s).windows];
    return list;
}

static void ATSend(UITouch *touch, CGPoint p, UITouchPhase phase) {
    [touch setPhase:phase];
    [touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
    void *hid = ATMakeHID(p, phase != UITouchPhaseEnded);
    if (!hid) return;
    [touch _setHidEvent:hid];
    UIEvent *event = [UIApplication.sharedApplication _touchesEvent];
    [event _clearTouches];
    [event _setHIDEvent:hid];
    [event _addTouch:touch forDelayedDelivery:NO];
    [UIApplication.sharedApplication sendEvent:event];
    CFRelease(hid);
}

static void ATTap(CGPoint screenPoint) {
    UIWindow *target = nil; UIView *view = nil; CGPoint p = CGPointZero;
    for (UIWindow *w in ATWindows()) {
        if (w == gOverlay || w.hidden || !w.userInteractionEnabled) continue;
        CGPoint local = [w convertPoint:screenPoint fromWindow:nil];
        UIView *hit = [w hitTest:local withEvent:nil];
        if (hit && (!target || w.windowLevel >= target.windowLevel)) { target = w; view = hit; p = local; }
    }
    if (!target) return;
    UITouch *touch = [UITouch new];
    [touch setWindow:target];
    [touch setTapCount:1];
    [touch _setLocationInWindow:p resetPrevious:YES];
    [touch setView:view];
    [touch _setIsFirstTouchForView:YES];
    if ([touch respondsToSelector:@selector(setGestureView:)]) [touch setGestureView:view];
    ATSend(touch, p, UITouchPhaseBegan);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ATSend(touch, p, UITouchPhaseEnded);
    });
}

// ===== Giao diện nổi =====
@interface ATOverlay : UIWindow
@end
@implementation ATOverlay
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    return (v == self || v == self.rootViewController.view) ? nil : v;
}
@end

@interface ATController : UIViewController
@property (nonatomic, strong) NSMutableArray<UILabel *> *markers;
@property (nonatomic, strong) UIButton *startButton;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) NSUInteger index;
@end

@implementation ATController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.markers = [NSMutableArray array];

    UIStackView *bar = [[UIStackView alloc] initWithFrame:CGRectMake(20, 80, 220, 40)];
    bar.distribution = UIStackViewDistributionFillEqually;
    bar.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75];
    bar.layer.cornerRadius = 10;
    [bar addArrangedSubview:[self button:@"＋ Điểm" action:@selector(addTapped)]];
    self.startButton = [self button:@"▶ Bắt đầu" action:@selector(toggle)];
    [bar addArrangedSubview:self.startButton];
    [bar addArrangedSubview:[self button:@"✕ Xóa" action:@selector(clear)]];
    [bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    [self.view addSubview:bar];

    for (size_t i = 0; i < sizeof(kPresets) / sizeof(kPresets[0]); i++) [self addMarker:kPresets[i]];
}

- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)addMarker:(CGPoint)p {
    UILabel *m = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 36, 36)];
    m.center = p;
    m.textAlignment = NSTextAlignmentCenter;
    m.textColor = UIColor.whiteColor;
    m.backgroundColor = [UIColor colorWithRed:1 green:0 blue:0 alpha:0.6];
    m.layer.cornerRadius = 18;
    m.clipsToBounds = YES;
    m.userInteractionEnabled = YES;
    [m addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    [self.markers addObject:m];
    m.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.markers.count];
    [self.view addSubview:m];
}

- (void)addTapped { [self addMarker:self.view.center]; }

- (void)drag:(UIPanGestureRecognizer *)g {
    CGPoint d = [g translationInView:self.view];
    g.view.center = CGPointMake(g.view.center.x + d.x, g.view.center.y + d.y);
    [g setTranslation:CGPointZero inView:self.view];
}

- (void)toggle {
    if (self.timer) { [self stop]; return; }
    if (!self.markers.count) return;
    self.index = 0;
    [self.startButton setTitle:@"■ Dừng" forState:UIControlStateNormal];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:kInterval target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (void)tick {
    if (self.index >= self.markers.count) {
        if (!kLoop) { [self stop]; return; }
        self.index = 0;
    }
    UILabel *m = self.markers[self.index++];
    ATTap([self.view convertPoint:m.center toView:nil]);
}

- (void)stop {
    [self.timer invalidate];
    self.timer = nil;
    [self.startButton setTitle:@"▶ Bắt đầu" forState:UIControlStateNormal];
}

- (void)clear {
    [self stop];
    [self.markers makeObjectsPerformSelector:@selector(removeFromSuperview)];
    [self.markers removeAllObjects];
}
@end

static void ATShow(void) {
    if (gOverlay) return;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        gOverlay = [[ATOverlay alloc] initWithWindowScene:(UIWindowScene *)s];
        gOverlay.windowLevel = UIWindowLevelAlert + 100;
        gOverlay.rootViewController = [ATController new];
        gOverlay.hidden = NO;
        break;
    }
}

%ctor {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ ATShow(); });
        }];
}
