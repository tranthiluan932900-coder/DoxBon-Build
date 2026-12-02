#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#pragma mark - DoxBon VDS Diagnostic Only

static NSString * const DBDiagnosticButtonTagKey = @"com.doxbon.vds.diagnostic.button";
static BOOL DBIsRelevantName(NSString *name) {
    NSArray *keys = @[@"Project", @"Timeline", @"Layer", @"Clip", @"Scene",
                      @"QR", @"Export", @"Media", @"Asset", @"Mixer",
                      @"Video", @"Photo", @"Composition", @"Beat"];
    for (NSString *key in keys) {
        if ([name rangeOfString:key options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}
static NSString *DBIndent(NSUInteger depth) {
    return [@"" stringByPaddingToLength:MIN(depth * 2, 40) withString:@" " startingAtIndex:0];
}
static void DBAppendObjectIvars(id object, NSMutableString *out, NSUInteger depth) {
    if (!object || depth > 3) return;
    Class cls = object_getClass(object);
    [out appendFormat:@"%@OBJECT %@ (%p)\n", DBIndent(depth),
     NSStringFromClass(cls) ?: @"UnknownClass", (__bridge void *)object];

    for (Class c = cls; c && c != NSObject.class; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(c, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0] != '@') continue; // only object ivars
            id value = nil;
            @try { value = object_getIvar(object, ivars[i]); }
            @catch (__unused NSException *e) { value = nil; }
            NSString *ivarName = [NSString stringWithUTF8String:ivar_getName(ivars[i]) ?: "ivar"];
            if (!value) {
                [out appendFormat:@"%@  %@ = nil\n", DBIndent(depth), ivarName];
            } else {
                [out appendFormat:@"%@  %@ -> %@\n", DBIndent(depth), ivarName,
                 NSStringFromClass(object_getClass(value)) ?: @"object"];
                if ([value isKindOfClass:NSArray.class] || [value isKindOfClass:NSDictionary.class]) {
                    NSUInteger n = [value respondsToSelector:@selector(count)] ? [value count] : 0;
                    [out appendFormat:@"%@    collection count=%lu\n", DBIndent(depth), (unsigned long)n];
                    if ([value isKindOfClass:NSArray.class]) {
                        NSArray *a = (NSArray *)value;
                        for (NSUInteger j = 0; j < MIN(a.count, 30); j++) {
                            id item = a[j];
                            [out appendFormat:@"%@      [%lu] %@\n", DBIndent(depth),
                             (unsigned long)j, item ? NSStringFromClass(object_getClass(item)) : @"nil"];
                        }
                    }
                }
            }
        }
        free(ivars);
    }
}
static void DBAppendViewTree(UIView *view, NSMutableString *out, NSUInteger depth) {
    if (!view || depth > 7) return;
    [out appendFormat:@"%@VIEW %@ frame=%@ hidden=%@ alpha=%.2f tag=%ld\n",
     DBIndent(depth), NSStringFromClass(object_getClass(view)),
     NSStringFromCGRect(view.frame), view.hidden ? @"YES" : @"NO",
     view.alpha, (long)view.tag];
    if (view.accessibilityIdentifier.length)
        [out appendFormat:@"%@  accessibilityIdentifier=%@\n", DBIndent(depth), view.accessibilityIdentifier];
    for (UIView *child in view.subviews) DBAppendViewTree(child, out, depth + 1);
}
static void DBAppendControllerTree(UIViewController *vc, NSMutableString *out, NSUInteger depth) {
    if (!vc || depth > 9) return;
    NSString *name = NSStringFromClass(object_getClass(vc)) ?: @"UnknownVC";
    [out appendFormat:@"%@VC %@ title=%@ viewLoaded=%@ presented=%@\n",
     DBIndent(depth), name, vc.title ?: @"", vc.isViewLoaded ? @"YES" : @"NO",
     vc.presentedViewController ? NSStringFromClass(object_getClass(vc.presentedViewController)) : @"none"];
    if (DBIsRelevantName(name)) DBAppendObjectIvars(vc, out, depth + 1);
    for (UIViewController *child in vc.childViewControllers)
        DBAppendControllerTree(child, out, depth + 1);
    if (vc.presentedViewController)
        DBAppendControllerTree(vc.presentedViewController, out, depth + 1);
}
static NSString *DBBuildDiagnostic(void) {
    NSMutableString *out = [NSMutableString stringWithString:
      @"DOXBON VDS — FULL READ-ONLY DIAGNOSTIC\n"
       "This report only reads runtime metadata and visible UI. It does not edit projects or invoke unknown private methods.\n\n"];
    NSBundle *bundle = NSBundle.mainBundle;
    [out appendFormat:@"APP\nBundle ID: %@\nName: %@\nVersion: %@\nBuild: %@\niOS: %@\nDevice: %@\nScreen: %@\n\n",
     bundle.bundleIdentifier ?: @"unknown",
     [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [bundle objectForInfoDictionaryKey:@"CFBundleName"] ?: @"unknown",
     [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown",
     [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"unknown",
     UIDevice.currentDevice.systemVersion ?: @"unknown",
     UIDevice.currentDevice.model ?: @"unknown",
     NSStringFromCGRect(UIScreen.mainScreen.bounds)];

    [out appendString:@"WINDOWS / LIVE VIEW CONTROLLERS\n"];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        [out appendFormat:@"SCENE %@ activation=%ld\n",
         NSStringFromClass(object_getClass(scene)), (long)scene.activationState];
        for (UIWindow *window in ws.windows) {
            [out appendFormat:@"WINDOW key=%@ hidden=%@ level=%.1f frame=%@\n",
             window.isKeyWindow ? @"YES" : @"NO", window.hidden ? @"YES" : @"NO",
             window.windowLevel, NSStringFromCGRect(window.frame)];
            if (window.rootViewController) {
                DBAppendControllerTree(window.rootViewController, out, 1);
                if (window.rootViewController.isViewLoaded)
                    DBAppendViewTree(window.rootViewController.view, out, 1);
            }
        }
    }

    [out appendString:@"\nLOADED RELEVANT CLASSES AND METHODS\n"];
    int total = objc_getClassList(NULL, 0);
    if (total > 0 && total < 60000) {
        Class *classes = (__unsafe_unretained Class *)calloc((size_t)total, sizeof(Class));
        int actual = objc_getClassList(classes, total);
        for (int i = 0; i < actual; i++) {
            Class cls = classes[i];
            NSString *className = NSStringFromClass(cls) ?: @"";
            if (!DBIsRelevantName(className)) continue;
            [out appendFormat:@"\nCLASS %@  superclass=%@\n", className,
             class_getSuperclass(cls) ? NSStringFromClass(class_getSuperclass(cls)) : @"none"];
            unsigned int count = 0;
            Method *methods = class_copyMethodList(cls, &count);
            for (unsigned int j = 0; j < count; j++) {
                [out appendFormat:@"  -[%@ %@]  encoding=%s\n", className,
                 NSStringFromSelector(method_getName(methods[j])),
                 method_getTypeEncoding(methods[j]) ?: "?"];
            }
            free(methods);
            count = 0;
            methods = class_copyMethodList(object_getClass(cls), &count);
            for (unsigned int j = 0; j < count; j++) {
                [out appendFormat:@"  +[%@ %@]  encoding=%s\n", className,
                 NSStringFromSelector(method_getName(methods[j])),
                 method_getTypeEncoding(methods[j]) ?: "?"];
            }
            free(methods);
        }
        free(classes);
    }

    [out appendString:@"\nNOTES\n"
      "- Method encodings describe signatures only; they do not prove safe arguments or correct call order.\n"
      "- Only live object ivars on relevant visible controllers are listed. No setter or private method is called.\n"
      "- Open the target Video Star screen (project / Multi-Layer / merge / export) before exporting a report for that screen.\n"];
    return out;
}

@interface DBDiagnosticPresenter : NSObject
+ (void)install;
@end

@implementation DBDiagnosticPresenter
+ (void)install {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIApplication *app = UIApplication.sharedApplication;
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                if (!window.isKeyWindow || !window.rootViewController) continue;
                UIButton *button = [window viewWithTag:730128];
                if (button) {
                    [window bringSubviewToFront:button];
                    return;
                }
                button = [UIButton buttonWithType:UIButtonTypeSystem];
                button.tag = 730128;
                button.frame = CGRectMake(12, window.bounds.size.height * 0.42, 54, 54);
                button.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
                button.backgroundColor = [UIColor colorWithRed:.28 green:.07 blue:.62 alpha:.96];
                button.layer.cornerRadius = 27;
                button.layer.borderWidth = 2;
                button.layer.borderColor = [UIColor colorWithRed:.75 green:.35 blue:1 alpha:1].CGColor;
                button.layer.shadowColor = UIColor.purpleColor.CGColor;
                button.layer.shadowOpacity = .8;
                button.layer.shadowRadius = 12;
                [button setTitle:@"DB\nINFO" forState:UIControlStateNormal];
                button.titleLabel.numberOfLines = 2;
                button.titleLabel.textAlignment = NSTextAlignmentCenter;
                button.titleLabel.font = [UIFont boldSystemFontOfSize:11];
                [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
                [button addTarget:self action:@selector(exportReportFrom:) forControlEvents:UIControlEventTouchUpInside];
                [window addSubview:button];
                return;
            }
        }
    });
}
+ (void)exportReportFrom:(UIButton *)sender {
    NSString *report = DBBuildDiagnostic();
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [docs stringByAppendingPathComponent:@"DoxBon_FULL_Runtime_Diagnostic.txt"];
    NSError *error = nil;
    if (![report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"DoxBon INFO"
          message:error.localizedDescription ?: @"Không thể lưu báo cáo." preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        UIViewController *vc = sender.window.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;
        [vc presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    share.popoverPresentationController.sourceView = sender;
    share.popoverPresentationController.sourceRect = sender.bounds;
    UIViewController *vc = sender.window.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    [vc presentViewController:share animated:YES completion:nil];
}
@end

@interface UIViewController (DBDiagnosticKeepButton)
- (void)db_diagnostic_viewDidAppear:(BOOL)animated;
@end

@implementation UIViewController (DBDiagnosticKeepButton)
+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method original = class_getInstanceMethod(self, @selector(viewDidAppear:));
        Method replacement = class_getInstanceMethod(self, @selector(db_diagnostic_viewDidAppear:));
        if (original && replacement) method_exchangeImplementations(original, replacement);
    });
}
- (void)db_diagnostic_viewDidAppear:(BOOL)animated {
    // After the app presents a new screen, reattach the floating diagnostic button.
    [self db_diagnostic_viewDidAppear:animated];
    dispatch_async(dispatch_get_main_queue(), ^{
        [DBDiagnosticPresenter install];
    });
}
@end

__attribute__((constructor))
static void DBDiagnosticOnlyLoad(void) {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter]
                addObserverForName:UIApplicationDidBecomeActiveNotification
                object:nil
                queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *notification) {
                    [DBDiagnosticPresenter install];
                }];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [DBDiagnosticPresenter install];
            });
        });
    }
}
