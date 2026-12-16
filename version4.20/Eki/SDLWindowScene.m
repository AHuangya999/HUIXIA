#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdio.h>

extern void eki_krkr_log_window(const char *description);

@interface EkiSDLWindowHook : NSObject
- (id)eki_initWithFrame:(CGRect)frame;
@end

@implementation EkiSDLWindowHook

- (id)eki_initWithFrame:(CGRect)frame
{
    struct objc_super sup;
    sup.receiver = self;
    sup.super_class = class_getSuperclass(object_getClass(self));
    typedef id (*SuperInit)(struct objc_super *, SEL, CGRect);
    UIWindow *window = ((SuperInit)objc_msgSendSuper)(&sup, @selector(initWithFrame:), frame);
    if (window == nil) {
        return nil;
    }

    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
            if (![candidate isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            if (candidate.activationState == UISceneActivationStateForegroundActive) {
                scene = (UIWindowScene *)candidate;
                break;
            }
            if (scene == nil && candidate.activationState == UISceneActivationStateForegroundInactive) {
                scene = (UIWindowScene *)candidate;
            }
        }
        if (scene != nil && window.windowScene != scene) {
            window.windowScene = scene;
            CGRect bounds = scene.coordinateSpace.bounds;
            if (bounds.size.width > 1.0 && bounds.size.height > 1.0) {
                window.frame = bounds;
            }
        }
    }
    window.windowLevel = UIWindowLevelNormal + 1.0;
    window.opaque = YES;
    window.backgroundColor = [UIColor blackColor];

    char description[256];
    snprintf(description, sizeof(description),
             "eki-sdl-hook scene=%s hidden=%d bounds=%.0fx%.0f",
             scene != nil ? "set" : "nil",
             window.hidden ? 1 : 0,
             window.bounds.size.width,
             window.bounds.size.height);
    eki_krkr_log_window(description);
    return window;
}

@end

void eki_hide_engine_frame(void)
{
}

static void (^ekiFrameFlushBlock)(void);

void eki_set_frame_flush_block(void (^block)(void))
{
    ekiFrameFlushBlock = [block copy];
}

void eki_flush_engine_frame(void)
{
    if (ekiFrameFlushBlock != nil) {
        ekiFrameFlushBlock();
    }
}

void eki_install_sdl_window_scene_hook(void)
{
    static BOOL installed = NO;
    if (installed) {
        return;
    }
    Class windowClass = NSClassFromString(@"SDL_uikitwindow");
    if (windowClass == Nil) {
        return;
    }
    SEL selector = @selector(initWithFrame:);
    Method hook = class_getInstanceMethod([EkiSDLWindowHook class], @selector(eki_initWithFrame:));
    if (hook == NULL) {
        return;
    }
    // 只加在 SDL 窗口类上。UIWindow 自己的 initWithFrame: 保持原样，避免影响绘匣主窗口。
    if (class_addMethod(windowClass, selector, method_getImplementation(hook), method_getTypeEncoding(hook))) {
        installed = YES;
    }
}
