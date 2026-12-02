// DoxBon VDS — Deep Runtime Diagnostic v3
// Read-only introspection. Does NOT mutate projects, invoke unknown private selectors,
// or use KVC. Object traversal is bounded and cycle-protected.

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdarg.h>
#import <unistd.h>

#pragma mark - Configuration
static const NSInteger DBButtonTag = 730129;
static const NSUInteger DBMaxObjectDepth = 4;
static const NSUInteger DBMaxCollectionItems = 40;
static const NSUInteger DBMaxViewDepth = 11;
static NSMutableString *DBReportBuffer;

static void DBLog(NSMutableString *out, NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args); [out appendString:s ?: @""];
}
static NSString *DBPad(NSUInteger n) {
    return [@"" stringByPaddingToLength:MIN(n, 48) withString:@" " startingAtIndex:0];
}
static NSString *DBClassName(id obj) {
    return obj ? (NSStringFromClass(object_getClass(obj)) ?: @"<unknown-class>") : @"nil";
}
static BOOL DBObjectIvar(Ivar iv) {
    const char *t = iv ? ivar_getTypeEncoding(iv) : NULL;
    return t && (t[0] == '@' || t[0] == '#');
}
static BOOL DBRelevantName(NSString *name) {
    NSString *s = name.lowercaseString;
    NSArray *keys = @[@"project", @"timeline", @"layer", @"clip", @"scene", @"qr",
                      @"export", @"media", @"asset", @"mixer", @"video", @"photo",
                      @"composition", @"beat", @"multi", @"effect", @"merge",
                      @"track", @"audio", @"song", @"image", @"picker", @"render"];
    for (NSString *key in keys) if ([s containsString:key]) return YES;
    return NO;
}
static BOOL DBIsFoundationContainer(id obj) {
    return [obj isKindOfClass:NSArray.class] || [obj isKindOfClass:NSDictionary.class] ||
           [obj isKindOfClass:NSSet.class] || [obj isKindOfClass:NSOrderedSet.class];
}
static NSString *DBValueSummary(id value) {
    if (!value) return @"nil";
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class] ||
        [value isKindOfClass:NSDate.class] || [value isKindOfClass:NSURL.class])
        return [[value description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if ([value isKindOfClass:NSValue.class]) return [value description];
    if ([value isKindOfClass:UIImage.class]) {
        UIImage *im = value; return [NSString stringWithFormat:@"UIImage %.0fx%.0f scale=%.1f", im.size.width, im.size.height, im.scale];
    }
    if (DBIsFoundationContainer(value)) return [NSString stringWithFormat:@"%@ count=%lu", DBClassName(value), (unsigned long)[value count]];
    return [NSString stringWithFormat:@"%@ (%p)", DBClassName(value), value];
}

#pragma mark - Safe object graph inspection
// Only expands app-relevant objects and common containers. UIKit view/controller graphs
// are handled by dedicated traversals, preventing an uncontrolled walk through all UIKit internals.
static void DBInspectObject(id obj, NSMutableString *out, NSUInteger depth, NSHashTable *visited);
static void DBInspectContainer(id obj, NSMutableString *out, NSUInteger depth, NSHashTable *visited) {
    NSUInteger count = [obj respondsToSelector:@selector(count)] ? (NSUInteger)[obj count] : 0;
    DBLog(out, @"%@CONTAINER %@ count=%lu\n", DBPad(depth * 2), DBClassName(obj), (unsigned long)count);
    if ([obj isKindOfClass:NSDictionary.class]) {
        __block NSUInteger i = 0;
        [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            if (i >= DBMaxCollectionItems) { *stop = YES; return; }
            DBLog(out, @"%@KEY %@ => %@\n", DBPad(depth * 2 + 2), DBValueSummary(key), DBValueSummary(value));
            if (value && (DBRelevantName(DBClassName(value)) || DBIsFoundationContainer(value)))
                DBInspectObject(value, out, depth + 1, visited);
            i++;
        }];
    } else {
        NSArray *items = nil;
        if ([obj isKindOfClass:NSArray.class]) items = (NSArray *)obj;
        else if ([obj isKindOfClass:NSSet.class]) items = [[(NSSet *)obj allObjects] sortedArrayUsingComparator:^NSComparisonResult(id a, id b) { return [DBValueSummary(a) compare:DBValueSummary(b)]; }];
        else if ([obj isKindOfClass:NSOrderedSet.class]) items = [(NSOrderedSet *)obj array];
        NSUInteger limit = MIN(items.count, DBMaxCollectionItems);
        for (NSUInteger i = 0; i < limit; i++) {
            id item = items[i];
            DBLog(out, @"%@[%lu] %@\n", DBPad(depth * 2 + 2), (unsigned long)i, DBValueSummary(item));
            if (item && (DBRelevantName(DBClassName(item)) || DBIsFoundationContainer(item)))
                DBInspectObject(item, out, depth + 1, visited);
        }
    }
    if (count > DBMaxCollectionItems) DBLog(out, @"%@... truncated after %lu entries\n", DBPad(depth * 2), (unsigned long)DBMaxCollectionItems);
}
static void DBInspectObject(id obj, NSMutableString *out, NSUInteger depth, NSHashTable *visited) {
    if (!obj || depth > DBMaxObjectDepth || [visited containsObject:obj]) return;
    [visited addObject:obj];
    NSString *clsName = DBClassName(obj);
    DBLog(out, @"%@OBJECT %@ %p\n", DBPad(depth * 2), clsName, obj);
    if (DBIsFoundationContainer(obj)) { DBInspectContainer(obj, out, depth, visited); return; }
    if ([obj isKindOfClass:NSString.class] || [obj isKindOfClass:NSNumber.class] ||
        [obj isKindOfClass:NSDate.class] || [obj isKindOfClass:NSURL.class] ||
        [obj isKindOfClass:NSValue.class] || [obj isKindOfClass:UIImage.class]) {
        DBLog(out, @"%@VALUE %@\n", DBPad(depth * 2 + 2), DBValueSummary(obj)); return;
    }
    // Avoid walking UIKit's enormous internal object graph. Controllers/views are handled elsewhere.
    if ([obj isKindOfClass:UIView.class] || [obj isKindOfClass:UIViewController.class] ||
        [obj isKindOfClass:UIWindow.class]) return;

    BOOL classRelevant = DBRelevantName(clsName);
    for (Class c = object_getClass(obj); c && c != NSObject.class; c = class_getSuperclass(c)) {
        unsigned int count = 0; Ivar *ivars = class_copyIvarList(c, &count);
        if (count) DBLog(out, @"%@IVARS %@ count=%u\n", DBPad(depth * 2 + 2), NSStringFromClass(c), count);
        for (unsigned int i = 0; i < count; i++) {
            Ivar iv = ivars[i]; const char *rawName = ivar_getName(iv); const char *rawType = ivar_getTypeEncoding(iv);
            NSString *name = rawName ? [NSString stringWithUTF8String:rawName] : @"?";
            NSString *type = rawType ? [NSString stringWithUTF8String:rawType] : @"?";
            if (!DBObjectIvar(iv)) {
                if (classRelevant || DBRelevantName(name)) DBLog(out, @"%@%@ : %@ (non-object; value not dereferenced)\n", DBPad(depth * 2 + 4), name, type);
                continue;
            }
            id value = nil; @try { value = object_getIvar(obj, iv); } @catch (__unused NSException *e) {}
            if (classRelevant || DBRelevantName(name) || (value && DBRelevantName(DBClassName(value))))
                DBLog(out, @"%@%@ : %@ = %@\n", DBPad(depth * 2 + 4), name, type, DBValueSummary(value));
            if (value && (DBRelevantName(name) || DBRelevantName(DBClassName(value)) || DBIsFoundationContainer(value)))
                DBInspectObject(value, out, depth + 1, visited);
        }
        free(ivars);
    }
}

#pragma mark - View and controller hierarchy
static void DBInspectView(UIView *view, NSMutableString *out, NSUInteger depth, NSHashTable *visited) {
    if (!view || depth > DBMaxViewDepth || [visited containsObject:view]) return;
    [visited addObject:view];
    DBLog(out, @"%@VIEW %@ frame=%@ hidden=%d alpha=%.2f tag=%ld interaction=%d\n",
          DBPad(depth * 2), DBClassName(view), NSStringFromCGRect(view.frame), view.hidden,
          view.alpha, (long)view.tag, view.userInteractionEnabled);
    if (view.accessibilityIdentifier.length) DBLog(out, @"%@accessibilityIdentifier=%@\n", DBPad(depth * 2 + 2), view.accessibilityIdentifier);
    if (view.accessibilityLabel.length) DBLog(out, @"%@accessibilityLabel=%@\n", DBPad(depth * 2 + 2), view.accessibilityLabel);
    if ([view isKindOfClass:UIControl.class]) {
        UIControl *control = (UIControl *)view;
        DBLog(out, @"%@CONTROL enabled=%d selected=%d state=%lu\n", DBPad(depth * 2 + 2), control.enabled, control.selected, (unsigned long)control.state);
    }
    NSUInteger n = MIN(view.subviews.count, 160);
    for (NSUInteger i = 0; i < n; i++) DBInspectView(view.subviews[i], out, depth + 1, visited);
    if (view.subviews.count > n) DBLog(out, @"%@... subviews truncated\n", DBPad(depth * 2 + 2));
}
static void DBInspectController(UIViewController *vc, NSMutableString *out, NSUInteger depth, NSHashTable *seenVC) {
    if (!vc || depth > 12 || [seenVC containsObject:vc]) return;
    [seenVC addObject:vc];
    DBLog(out, @"\n%@CONTROLLER %@ %p title=%@ loaded=%d viewAppeared=%d presenting=%@ presented=%@\n",
          DBPad(depth * 2), DBClassName(vc), vc, vc.title ?: @"", vc.isViewLoaded, vc.isViewLoaded && vc.view.window != nil,
          vc.presentingViewController ? DBClassName(vc.presentingViewController) : @"nil",
          vc.presentedViewController ? DBClassName(vc.presentedViewController) : @"nil");
    DBLog(out, @"%@navigation=%@ tab=%@ children=%lu\n", DBPad(depth * 2 + 2),
          vc.navigationController ? DBClassName(vc.navigationController) : @"nil",
          vc.tabBarController ? DBClassName(vc.tabBarController) : @"nil", (unsigned long)vc.childViewControllers.count);
    NSHashTable *objectVisited = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    DBInspectObject(vc, out, depth + 1, objectVisited);
    if (vc.isViewLoaded) {
        NSHashTable *viewVisited = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
        DBLog(out, @"%@VIEW TREE BEGIN\n", DBPad(depth * 2 + 2));
        DBInspectView(vc.view, out, depth + 2, viewVisited);
        DBLog(out, @"%@VIEW TREE END\n", DBPad(depth * 2 + 2));
    }
    for (UIViewController *child in vc.childViewControllers) DBInspectController(child, out, depth + 1, seenVC);
    if ([vc isKindOfClass:UINavigationController.class])
        for (UIViewController *item in ((UINavigationController *)vc).viewControllers) DBInspectController(item, out, depth + 1, seenVC);
    if ([vc isKindOfClass:UITabBarController.class])
        for (UIViewController *item in ((UITabBarController *)vc).viewControllers) DBInspectController(item, out, depth + 1, seenVC);
    if (vc.presentedViewController) DBInspectController(vc.presentedViewController, out, depth + 1, seenVC);
}

#pragma mark - Runtime class metadata
static void DBInspectClass(Class cls, NSMutableString *out) {
    if (!cls) return;
    DBLog(out, @"\nCLASS %@ superclass=%@ image=%s\n", NSStringFromClass(cls),
          class_getSuperclass(cls) ? NSStringFromClass(class_getSuperclass(cls)) : @"nil",
          class_getImageName(cls) ?: "?");
    unsigned int pc = 0; objc_property_t *props = class_copyPropertyList(cls, &pc);
    DBLog(out, @"PROPERTIES count=%u\n", pc);
    for (unsigned int i = 0; i < pc; i++) {
        const char *name = property_getName(props[i]); const char *attrs = property_getAttributes(props[i]);
        DBLog(out, @"  @property %s attrs=%s\n", name ?: "?", attrs ?: "?");
    }
    free(props);
    unsigned int prc = 0; Protocol *__unsafe_unretained *protocols = class_copyProtocolList(cls, &prc);
    DBLog(out, @"PROTOCOLS count=%u\n", prc);
    for (unsigned int i = 0; i < prc; i++) DBLog(out, @"  <%s>\n", protocol_getName(protocols[i]));
    free(protocols);
    for (Class c = cls; c && c != NSObject.class; c = class_getSuperclass(c)) {
        unsigned int mc = 0; Method *methods = class_copyMethodList(c, &mc);
        DBLog(out, @"METHODS declared by %@ count=%u\n", NSStringFromClass(c), mc);
        for (unsigned int i = 0; i < mc; i++)
            DBLog(out, @"  -[%@ %@] encoding=%s\n", NSStringFromClass(c), NSStringFromSelector(method_getName(methods[i])), method_getTypeEncoding(methods[i]) ?: "?");
        free(methods);
    }
    Class meta = object_getClass(cls); unsigned int cm = 0; Method *classMethods = class_copyMethodList(meta, &cm);
    DBLog(out, @"CLASS METHODS count=%u\n", cm);
    for (unsigned int i = 0; i < cm; i++)
        DBLog(out, @"  +[%@ %@] encoding=%s\n", NSStringFromClass(cls), NSStringFromSelector(method_getName(classMethods[i])), method_getTypeEncoding(classMethods[i]) ?: "?");
    free(classMethods);
}

static NSString *DBBuildReport(void) {
    NSMutableString *out = [NSMutableString string];
    DBLog(out, @"DOXBON VDS — DEEP RUNTIME DIAGNOSTIC v3\nGenerated: %@\n", NSDate.date);
    NSBundle *b = NSBundle.mainBundle;
    DBLog(out, @"\n=== APP / DEVICE ===\nBundle=%@\nName=%@\nVersion=%@\nBuild=%@\niOS=%@\nDevice=%@\nScreen=%@\n",
          b.bundleIdentifier ?: @"?", [b objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [b objectForInfoDictionaryKey:@"CFBundleName"] ?: @"?",
          [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?", [b objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?",
          UIDevice.currentDevice.systemVersion, UIDevice.currentDevice.model, NSStringFromCGRect(UIScreen.mainScreen.bounds));
    DBLog(out, @"\n=== RUNTIME / MEMORY ===\nProcess=%d\nMainBundlePath=%@\n", getpid(), b.bundlePath);

    DBLog(out, @"\n=== WINDOWS / LIVE CONTROLLER TREES ===\n");
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        DBLog(out, @"SCENE %@ activation=%ld coordinateSpace=%@\n", DBClassName(scene), (long)scene.activationState, NSStringFromCGRect(ws.coordinateSpace.bounds));
        for (NSUInteger i = 0; i < ws.windows.count; i++) {
            UIWindow *w = ws.windows[i];
            DBLog(out, @"WINDOW[%lu] %@ key=%d hidden=%d level=%.1f frame=%@ root=%@\n", (unsigned long)i,
                  DBClassName(w), w.isKeyWindow, w.hidden, w.windowLevel, NSStringFromCGRect(w.frame), w.rootViewController ? DBClassName(w.rootViewController) : @"nil");
            if (w.rootViewController) {
                NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
                DBInspectController(w.rootViewController, out, 1, seen);
            }
        }
    }

    DBLog(out, @"\n=== KNOWN VIDEO STAR CLASSES ===\n");
    NSArray *known = @[@"MultiLayerEngine", @"MultiLayerLayer", @"MultiLayerNavController", @"MultiLayerWizEffectVC",
                       @"VideoReviewEditVC", @"ClipMixerVC", @"RootViewController", @"ProjectInterface",
                       @"SwiftProjectInterface", @"TimelineView", @"QRLibrary", @"QRLibraryNavController",
                       @"ProjectFileManager", @"ProjectCompositionBuilder"];
    for (NSString *name in known) {
        Class cls = NSClassFromString(name);
        DBLog(out, @"\n%@ => %@\n", name, cls ? @"FOUND" : @"not loaded / absent");
        if (cls) DBInspectClass(cls, out);
    }

    DBLog(out, @"\n=== ALL LOADED RELEVANT CLASSES ===\n");
    int total = objc_getClassList(NULL, 0); DBLog(out, @"objc_getClassList total=%d\n", total);
    if (total > 0 && total < 100000) {
        Class *classes = calloc((size_t)total, sizeof(Class)); int actual = objc_getClassList(classes, total);
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (int i = 0; i < actual; i++) {
            const char *n = class_getName(classes[i]); if (!n) continue;
            NSString *name = [NSString stringWithUTF8String:n]; if (DBRelevantName(name)) [names addObject:name];
        }
        [names sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        for (NSString *name in names) DBLog(out, @"%@\n", name);
        DBLog(out, @"Relevant class count=%lu\n", (unsigned long)names.count); free(classes);
    }
    DBLog(out, @"\n=== SAFETY / LIMITS ===\n"
          "- Read-only metadata inspection; no project edits and no unknown private method invocation.\n"
          "- Object graph traversal is bounded to depth %lu and %lu entries per collection; repeated objects are skipped.\n"
          "- Non-object ivars are reported by type only; their raw memory is not read.\n"
          "- Open the exact target screen before exporting: project timeline, Multi-Layer, QR/Merge, or export.\n"
          "- A class appearing in the report does not prove its methods are safe to call or that a usable instance exists.\n", (unsigned long)DBMaxObjectDepth, (unsigned long)DBMaxCollectionItems);
    return out;
}

#pragma mark - Floating diagnostic control
@interface DBDiagnosticPresenter : NSObject
+ (void)install;
+ (void)exportFrom:(UIButton *)sender;
@end
@implementation DBDiagnosticPresenter
+ (UIWindow *)activeWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow && !w.hidden) return w;
    return UIApplication.sharedApplication.keyWindow;
}
+ (UIViewController *)topController:(UIViewController *)vc {
    if (!vc) return nil;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    if ([vc isKindOfClass:UINavigationController.class]) return [self topController:((UINavigationController *)vc).topViewController ?: vc];
    if ([vc isKindOfClass:UITabBarController.class]) return [self topController:((UITabBarController *)vc).selectedViewController ?: vc];
    return vc;
}
+ (void)install {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = [self activeWindow]; if (!w) return;
        UIButton *button = [w viewWithTag:DBButtonTag];
        if (!button) {
            button = [UIButton buttonWithType:UIButtonTypeSystem]; button.tag = DBButtonTag;
            button.frame = CGRectMake(12, MAX(100, w.bounds.size.height * .42), 58, 58);
            button.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
            button.backgroundColor = [UIColor colorWithRed:.25 green:.04 blue:.58 alpha:.96];
            button.layer.cornerRadius = 29; button.layer.borderWidth = 2;
            button.layer.borderColor = [UIColor colorWithRed:.78 green:.4 blue:1 alpha:1].CGColor;
            button.layer.shadowColor = UIColor.purpleColor.CGColor; button.layer.shadowOpacity = .8; button.layer.shadowRadius = 10;
            [button setTitle:@"DEEP\nINFO" forState:UIControlStateNormal]; button.titleLabel.numberOfLines = 2;
            button.titleLabel.textAlignment = NSTextAlignmentCenter; button.titleLabel.font = [UIFont boldSystemFontOfSize:10];
            [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            [button addTarget:self action:@selector(exportFrom:) forControlEvents:UIControlEventTouchUpInside];
            [w addSubview:button];
        } else [w bringSubviewToFront:button];
    });
}
+ (void)exportFrom:(UIButton *)sender {
    NSString *report = DBBuildReport();
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [docs stringByAppendingPathComponent:@"DoxBon_DEEP_Runtime_Diagnostic_v3.txt"];
    NSError *error = nil;
    if (![report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        UIViewController *top = [self topController:sender.window.rootViewController];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"DoxBon Deep Info" message:error.localizedDescription ?: @"Không lưu được báo cáo." preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [top presentViewController:a animated:YES completion:nil]; return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    if (share.popoverPresentationController) { share.popoverPresentationController.sourceView = sender; share.popoverPresentationController.sourceRect = sender.bounds; }
    UIViewController *top = [self topController:sender.window.rootViewController];
    [top presentViewController:share animated:YES completion:nil];
}
@end

@interface UIViewController (DBDeepDiagnosticHook)
- (void)dbdeep_viewDidAppear:(BOOL)animated;
@end
@implementation UIViewController (DBDeepDiagnosticHook)
+ (void)load {
    static dispatch_once_t once; dispatch_once(&once, ^{
        Method original = class_getInstanceMethod(self, @selector(viewDidAppear:));
        Method replacement = class_getInstanceMethod(self, @selector(dbdeep_viewDidAppear:));
        if (original && replacement) method_exchangeImplementations(original, replacement);
    });
}
- (void)dbdeep_viewDidAppear:(BOOL)animated {
    [self dbdeep_viewDidAppear:animated];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [DBDiagnosticPresenter install]; });
}
@end

__attribute__((constructor)) static void DBDiagnosticDeepLoad(void) {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *n) { [DBDiagnosticPresenter install]; }];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [DBDiagnosticPresenter install]; });
        });
    }
}
