#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <roothide.h>

// Shows Apple's own iCloud terms sheet when sign-in is refused with a pending-terms 409.
// It never agrees by itself. The sign-in credential stays in memory and is never logged.

@interface AAUIGenericTermsRemoteUI : NSObject
- (instancetype)initWithAccount:(id)account inStore:(id)store;
- (void)setDelegate:(id)delegate;
- (void)setAdditionalHeaders:(NSDictionary *)headers;
- (void)presentFromViewController:(UIViewController *)controller modal:(BOOL)modal;
- (void)_cleanUpAndDismissWithSuccess:(BOOL)success agreeURL:(id)url serverInfo:(id)info;
@end

@interface NSObject (TermsAccounts)
- (id)accountTypeWithAccountTypeIdentifier:(NSString *)identifier;
- (id)initWithAccountType:(id)type;
- (void)setUsername:(NSString *)username;
- (void)aa_setPassword:(NSString *)password;
@end

static NSString *gAuth;
static NSDictionary *gHeaders;
static AAUIGenericTermsRemoteUI *gTerms;
static id gDelegate;
static UIViewController *gPresenter;
static NSString *gLastError;
static NSString *gTermsCookie; // "termsAccepted=…" from a successful agree; memory only

static void note(NSString *line) {
    FILE *f = fopen(jbroot("/tmp/aaterms.log"), "a");
    if (!f) return;
    fprintf(f, "%s %s\n", NSDate.date.description.UTF8String, line.UTF8String);
    fclose(f);
}

@interface AATermsDelegate : NSObject
@end
@implementation AATermsDelegate
- (void)finish:(BOOL)success {
    note([NSString stringWithFormat:@"terms finished success=%d", success]);
    dispatch_async(dispatch_get_main_queue(), ^{ gTerms = nil; });
}
- (void)genericTermsRemoteUI:(id)ui didFinishWithSuccess:(BOOL)success {
    [self finish:success];
}
- (void)genericTermsRemoteUI:(id)ui didFinishWithSuccess:(BOOL)success serverInfo:(id)info {
    [self finish:success];
}
@end

static UIViewController *topController(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.isKeyWindow) continue;
            UIViewController *top = window.rootViewController;
            while (top.presentedViewController) top = top.presentedViewController;
            return top;
        }
    }
    return nil;
}

static void showTerms(void) {
    if (gTerms) return;
    NSString *auth = gAuth;
    if (![auth hasPrefix:@"Basic "]) { note(@"no sign-in credential captured"); return; }
    NSData *raw = [[NSData alloc] initWithBase64EncodedString:[auth substringFromIndex:6] options:0];
    NSString *pair = raw ? [[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding] : nil;
    NSRange colon = pair ? [pair rangeOfString:@":"] : NSMakeRange(NSNotFound, 0);
    if (colon.location == NSNotFound) { note(@"unexpected credential format"); return; }
    @try {
        id store = [NSClassFromString(@"ACAccountStore") new];
        id type = [store accountTypeWithAccountTypeIdentifier:@"com.apple.account.AppleAccount"];
        id account = [[NSClassFromString(@"ACAccount") alloc] initWithAccountType:type];
        [account setUsername:[pair substringToIndex:colon.location]];
        if ([account respondsToSelector:@selector(aa_setPassword:)])
            [account aa_setPassword:[pair substringFromIndex:colon.location + 1]];
        UIViewController *top = topController();
        AAUIGenericTermsRemoteUI *ui = [[NSClassFromString(@"AAUIGenericTermsRemoteUI") alloc] initWithAccount:account inStore:store];
        if (!ui || !top) { note([NSString stringWithFormat:@"cannot present ui=%d top=%d", ui != nil, top != nil]); return; }
        if (!gDelegate) gDelegate = [AATermsDelegate new];
        [ui setDelegate:gDelegate];
        [ui setAdditionalHeaders:gHeaders];
        gTerms = ui;
        gPresenter = top;
        note([NSString stringWithFormat:@"presenting terms from %@", NSStringFromClass(top.class)]);
        [ui presentFromViewController:top modal:YES];
    } @catch (NSException *e) {
        note([NSString stringWithFormat:@"exception %@: %@", e.name, e.reason]);
    }
}

static void closeTerms(void) {
    if (gPresenter.presentedViewController) {
        note([NSString stringWithFormat:@"closing %@", NSStringFromClass(gPresenter.presentedViewController.class)]);
        [gPresenter dismissViewControllerAnimated:YES completion:nil];
    }
    gPresenter = nil;
    gTerms = nil;
}

// Says plainly that sign-in failed, unless an alert is already on screen.
static void showFailure(NSInteger status) {
    UIViewController *top = topController();
    if (!top || [top isKindOfClass:UIAlertController.class]) return;
    NSString *code = gLastError ?: [NSString stringWithFormat:@"HTTP %ld", (long)status];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"iCloud 登录失败"
        message:[NSString stringWithFormat:@"iCloud 没有登录成功。\n\n%@", code] preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    note([NSString stringWithFormat:@"showing failure alert %@", code]);
    [top presentViewController:alert animated:YES completion:nil];
}

// Keeps the cookie Apple issued for the agreement the person just made.
static void keepTermsCookie(NSHTTPURLResponse *response) {
    if (response.statusCode != 200) return;
    for (NSHTTPCookie *cookie in [NSHTTPCookie cookiesWithResponseHeaderFields:response.allHeaderFields forURL:response.URL]) {
        if (![cookie.name isEqualToString:@"termsAccepted"]) continue;
        gTermsCookie = [NSString stringWithFormat:@"%@=%@", cookie.name, cookie.value];
        note(@"kept terms cookie");
    }
}

// The sign-in request that follows the agreement carries that cookie explicitly.
static NSURLRequest *withTermsCookie(NSURLRequest *request) {
    if (!gTermsCookie || ![request.URL.host hasSuffix:@"icloud.com"] ||
        ![request.URL.path hasSuffix:@"/setup/signin/v2/login"]) return request;
    NSMutableArray *parts = [NSMutableArray array];
    NSString *existing = [request valueForHTTPHeaderField:@"Cookie"];
    if (existing.length) [parts addObject:existing];
    for (NSHTTPCookie *cookie in [NSHTTPCookieStorage.sharedHTTPCookieStorage cookiesForURL:request.URL]) {
        if (![cookie.name isEqualToString:@"termsAccepted"])
            [parts addObject:[NSString stringWithFormat:@"%@=%@", cookie.name, cookie.value]];
    }
    [parts addObject:gTermsCookie];
    NSMutableURLRequest *copy = [request mutableCopy];
    copy.HTTPShouldHandleCookies = NO;
    [copy setValue:[parts componentsJoinedByString:@"; "] forHTTPHeaderField:@"Cookie"];
    note(@"added terms cookie to sign-in request");
    return copy;
}

// Polls a task until it completes, then records the status and whether termsAccepted appears. No values.
static void watch(NSURLSessionTask *task, NSString *label, int tries) {
    if (task.state != NSURLSessionTaskStateCompleted && tries > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
            watch(task, label, tries - 1);
        });
        return;
    }
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
    if (![response isKindOfClass:NSHTTPURLResponse.class]) response = nil;
    NSString *setCookie = response.allHeaderFields[@"Set-Cookie"];
    NSString *sent = [task.currentRequest valueForHTTPHeaderField:@"Cookie"];
    BOOL stored = NO;
    for (NSHTTPCookie *cookie in [NSHTTPCookieStorage.sharedHTTPCookieStorage cookiesForURL:task.currentRequest.URL])
        if ([cookie.name isEqualToString:@"termsAccepted"]) stored = YES;
    note([NSString stringWithFormat:@"%@ done state=%ld status=%ld bytes=%lld error=%ld setsTermsCookie=%d sentTermsCookie=%d storedTermsCookie=%d",
          label, (long)task.state, (long)response.statusCode, task.countOfBytesReceived, (long)task.error.code,
          [setCookie containsString:@"termsAccepted"], [sent containsString:@"termsAccepted"], stored]);
    if ([label isEqualToString:@"agree"]) {
        keepTermsCookie(response);
        closeTerms();
    }
    // Give the system time to show its own alert first. A pending-terms refusal opens the sheet instead.
    NSInteger status = response.statusCode;
    if ([label isEqualToString:@"login"] && status >= 400) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (!gTerms && ![gLastError isEqualToString:@"MOBILEME_TERMS_OF_SERVICE_UPDATE"]) showFailure(status);
        });
    }
}

%hook AAUIGenericTermsRemoteUI
- (void)_loadRequestPreferringPassword:(BOOL)preferPassword {
    note([NSString stringWithFormat:@"load request preferPassword=%d (forcing 1)", preferPassword]);
    %orig(YES);
}
- (void)remoteUIController:(id)controller shouldLoadRequest:(NSURLRequest *)request redirectResponse:(id)redirect withCompletionHandler:(id)completion {
    note([NSString stringWithFormat:@"should load %@%@ auth=%d", request.URL.host, request.URL.path,
          [request valueForHTTPHeaderField:@"Authorization"] != nil]);
    %orig;
}
- (void)remoteUIController:(id)controller didReceiveObjectModel:(id)model actionSignal:(NSUInteger *)signal {
    note(@"received page");
    %orig;
}
- (void)remoteUIController:(id)controller didPresentObjectModel:(id)model modally:(BOOL)modally {
    note(@"page presented");
    %orig;
}
- (void)_renewCredentialsWithCompletion:(id)completion {
    // Never retry: repeated failed authentication can get the account flagged.
    note(@"server rejected credential, giving up");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self _cleanUpAndDismissWithSuccess:NO agreeURL:nil serverInfo:nil];
        gTerms = nil;
    });
}
- (void)_addHeadersToRequest:(NSMutableURLRequest *)request {
    %orig;
    [gHeaders enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:key];
    }];
}
- (void)_displayConnectionErrorAndDismiss {
    note(@"connection error");
    %orig;
}
- (void)_cleanUpAndDismissWithSuccess:(BOOL)success agreeURL:(id)url serverInfo:(id)info {
    note([NSString stringWithFormat:@"dismiss success=%d", success]);
    %orig;
}
%end

%hook __NSCFLocalSessionTask
- (void)resume {
    NSURLRequest *request = [(NSURLSessionTask *)self currentRequest];
    if ([request.URL.path hasSuffix:@"/setup/signin/v2/login"]) {
        NSString *auth = [request valueForHTTPHeaderField:@"Authorization"];
        if (auth) {
            gAuth = [auth copy];
            // Device headers Apple saw on the sign-in request, minus the ones describing its body.
            NSMutableDictionary *headers = [request.allHTTPHeaderFields mutableCopy];
            for (NSString *key in headers.allKeys) {
                if ([@[@"content-type", @"content-length", @"accept", @"host"] containsObject:key.lowercaseString])
                    [headers removeObjectForKey:key];
            }
            gHeaders = [headers copy];
        }
        gLastError = nil;
        note([NSString stringWithFormat:@"saw sign-in request, credential=%d", auth != nil]);
    } else if (gTerms && request.URL.host) {
        note([NSString stringWithFormat:@"request %@%@ headers=%@", request.URL.host, request.URL.path,
              [request.allHTTPHeaderFields.allKeys componentsJoinedByString:@","]]);
    }
    %orig;
    NSString *path = request.URL.path;
    NSString *label = [path hasSuffix:@"/iosbuddy/ui/agree"] ? @"agree"
        : [path hasSuffix:@"/setup/signin/v2/login"] ? @"login" : nil;
    if (label) {
        NSURLSessionTask *task = (NSURLSessionTask *)self;
        dispatch_async(dispatch_get_main_queue(), ^{ watch(task, label, 120); });
    }
}
%end

%hook __NSURLSessionLocal
- (id)dataTaskWithRequest:(NSURLRequest *)request {
    return %orig(withTermsCookie(request));
}
- (id)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(id)completion {
    return %orig(withTermsCookie(request), completion);
}
%end

%hook NSPropertyListSerialization
+ (id)propertyListWithData:(NSData *)data options:(NSPropertyListReadOptions)options format:(NSPropertyListFormat *)format error:(NSError **)error {
    id plist = %orig;
    if ([plist isKindOfClass:NSDictionary.class] && plist[@"ErrorID"] && plist[@"localizedError"])
        {
        gLastError = [plist[@"ErrorID"] description];
        note([NSString stringWithFormat:@"server error %@", gLastError]);
    }
    if ([plist isKindOfClass:NSDictionary.class] &&
        [plist[@"ErrorID"] isEqual:@"MOBILEME_TERMS_OF_SERVICE_UPDATE"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ showTerms(); });
    }
    return plist;
}
%end

%ctor {
    dlopen("/System/Library/PrivateFrameworks/AppleAccountUI.framework/AppleAccountUI", RTLD_NOW);
    %init;
    note(@"loaded 0.0.7");
}
