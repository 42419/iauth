#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>

// Lists terms-related classes and methods. Uses the runtime only: no messages are sent to them.
static void dump(Class cls, const char *prefix, BOOL all) {
    unsigned int n = 0;
    Method *methods = class_copyMethodList(cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        const char *name = sel_getName(method_getName(methods[i]));
        if (all || strcasestr(name, "terms"))
            printf("  %s[%s %s]  %s\n", prefix, class_getName(cls), name, method_getTypeEncoding(methods[i]) ?: "");
    }
    free(methods);
}

int main(void) {
    for (NSString *fw in @[@"AppleAccount", @"AppleAccountUI", @"AuthKit", @"AuthKitUI", @"AppleIDSSOAuthentication"]) {
        NSString *path = [NSString stringWithFormat:@"/System/Library/PrivateFrameworks/%@.framework/%@", fw, fw];
        printf("dlopen %s: %s\n", fw.UTF8String, dlopen(path.UTF8String, RTLD_NOW) ? "ok" : dlerror());
    }
    unsigned int count = 0;
    Class *classes = objc_copyClassList(&count);
    for (unsigned int i = 0; i < count; i++) {
        const char *name = class_getName(classes[i]);
        BOOL terms = strcasestr(name, "terms") != NULL;
        if (!terms && strncmp(name, "AA", 2) && strncmp(name, "AK", 2)) continue;
        if (terms) printf("CLASS %s : %s\n", name, class_getName(class_getSuperclass(classes[i])) ?: "-");
        dump(classes[i], "-", terms);
        dump(object_getClass(classes[i]), "+", terms);
    }
    free(classes);
    return 0;
}
