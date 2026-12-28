#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach_time.h>

static const NSTimeInterval kInterval = 0.5;   // giây giữa hai lần chạm
static const BOOL kLoop = YES;                 // NO = chạy một lượt rồi dừng
static BOOL gSynthetic = NO;                   // đang gửi chạm giả lập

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
    gSynthetic = YES;
    [UIApplication.sharedApplication sendEvent:event];
    gSynthetic = NO;
    CFRelease(hid);
}

static void ATTap(CGPoint screenPoint) {
    UIWindow *target = nil; UIView *view = nil; CGPoint p = CGPointZero;
    for (UIWindow *w in ATWindows()) {
        if (w == gOverlay || w.hidden || !w.userInteractionEnabled) continue;
        NSString *cls = NSStringFromClass(w.class);
        if ([cls containsString:@"Keyboard"] || [cls containsString:@"TextEffects"]) continue;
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

@interface ATController : UIViewController <UITextViewDelegate>
@property (nonatomic, strong) UITextView *listView;
@property (nonatomic, strong) UILabel *coordLabel;
@property (nonatomic, strong) NSArray<NSValue *> *points;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, weak) UIWindow *appWindow;
@property (nonatomic) NSUInteger index;
@end

static ATController *gController;

@implementation ATController
- (void)viewDidLoad {
    [super viewDidLoad];
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(20, 60, 240, 240)];
    panel.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.9];
    panel.layer.cornerRadius = 12;
    [self.view addSubview:panel];

    UILabel *title = [self label:CGRectMake(0, 0, 240, 36) text:@"Solo/Rally Boss"];
    title.font = [UIFont boldSystemFontOfSize:17];
    title.userInteractionEnabled = YES;   // kéo tiêu đề để di chuyển bảng
    [title addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    [panel addSubview:title];

    self.listView = [[UITextView alloc] initWithFrame:CGRectMake(10, 40, 220, 110)];
    self.listView.backgroundColor = UIColor.whiteColor;
    self.listView.textColor = UIColor.blackColor;
    self.listView.font = [UIFont systemFontOfSize:14];
    self.listView.layer.cornerRadius = 6;
    self.listView.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    self.listView.autocorrectionType = UITextAutocorrectionTypeNo;
    self.listView.delegate = self;
    self.listView.text = [NSUserDefaults.standardUserDefaults stringForKey:@"ATList"] ?: @"200,400";
    UIToolbar *tb = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    tb.items = @[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],
        [[UIBarButtonItem alloc] initWithTitle:@"Xong" style:UIBarButtonItemStyleDone target:self action:@selector(closeKeyboard)]];
    self.listView.inputAccessoryView = tb;
    [panel addSubview:self.listView];

    [panel addSubview:[self button:@"Bắt đầu" frame:CGRectMake(10, 158, 105, 36) color:UIColor.systemGreenColor action:@selector(start)]];
    [panel addSubview:[self button:@"Dừng lại" frame:CGRectMake(125, 158, 105, 36) color:UIColor.systemRedColor action:@selector(stop)]];

    self.coordLabel = [self label:CGRectMake(10, 202, 220, 28) text:@"Chạm: x = –, y = –"];
    [panel addSubview:self.coordLabel];
}

- (UILabel *)label:(CGRect)frame text:(NSString *)text {
    UILabel *l = [[UILabel alloc] initWithFrame:frame];
    l.text = text;
    l.textColor = UIColor.whiteColor;
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (UIButton *)button:(NSString *)title frame:(CGRect)frame color:(UIColor *)color action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = frame;
    b.backgroundColor = color;
    b.layer.cornerRadius = 8;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)drag:(UIPanGestureRecognizer *)g {
    UIView *panel = g.view.superview;
    CGPoint d = [g translationInView:self.view];
    panel.center = CGPointMake(panel.center.x + d.x, panel.center.y + d.y);
    [g setTranslation:CGPointZero inView:self.view];
}

// Bàn phím chỉ gõ được khi cửa sổ nổi là key window
- (void)textViewDidBeginEditing:(UITextView *)t {
    for (UIWindow *w in ATWindows()) if (w.isKeyWindow && w != gOverlay) self.appWindow = w;
    [gOverlay makeKeyWindow];
}

- (void)textViewDidEndEditing:(UITextView *)t {
    [NSUserDefaults.standardUserDefaults setObject:t.text forKey:@"ATList"];
    [self.appWindow makeKeyWindow];
}

- (void)closeKeyboard { [self.view endEditing:YES]; }

- (void)showPoint:(CGPoint)p {
    self.coordLabel.text = [NSString stringWithFormat:@"Chạm: x = %.0f, y = %.0f", p.x, p.y];
}

// Mỗi dòng một điểm "x,y"; dòng sai định dạng được bỏ qua
- (NSArray<NSValue *> *)parseList {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *line in [self.listView.text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSScanner *sc = [NSScanner scannerWithString:line];
        double x, y;
        if ([sc scanDouble:&x] && [sc scanString:@"," intoString:NULL] && [sc scanDouble:&y])
            [out addObject:[NSValue valueWithCGPoint:CGPointMake(x, y)]];
    }
    return out;
}

- (void)start {
    [self closeKeyboard];
    [self stop];
    self.points = [self parseList];
    if (!self.points.count) { self.coordLabel.text = @"Danh sách chưa hợp lệ"; return; }
    self.index = 0;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:kInterval target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (void)tick {
    if (self.index >= self.points.count) {
        if (!kLoop) { [self stop]; return; }
        self.index = 0;
    }
    ATTap(self.points[self.index++].CGPointValue);
}

- (void)stop {
    [self.timer invalidate];
    self.timer = nil;
}
@end

// ===== Đọc tọa độ mỗi khi người dùng chạm =====
%hook UIApplication
- (void)sendEvent:(UIEvent *)event {
    if (!gSynthetic && event.type == UIEventTypeTouches) {
        for (UITouch *t in event.allTouches) {
            if (t.phase != UITouchPhaseBegan || !t.window) continue;
            [gController showPoint:[t.window convertPoint:[t locationInView:nil] toWindow:nil]];
        }
    }
    %orig;
}
%end

static void ATShow(void) {
    if (gOverlay) return;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        gOverlay = [[ATOverlay alloc] initWithWindowScene:(UIWindowScene *)s];
        gOverlay.windowLevel = UIWindowLevelAlert + 100;
        gOverlay.rootViewController = (gController = [ATController new]);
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
