// 读当前进程「实际被系统授予」的 application-groups。
//
// SecTaskCreateFromSelf / SecTaskCopyValueForEntitlement 在 Security.framework 里，
// 但它们的头文件是私有的（不随 SDK 公开），所以 Swift 里 import Security 也找不到
// （Xcode 会报 cannot find 'SecTaskCreateFromSelf' in scope）。
// 这里自己声明原型直接调：两者都是 Security.framework 导出的符号（iOS 8+），
// 链接没有问题；头文件不公开只是没法被 Swift 看见。
//
// 为什么要读它：自签证书的 provisioning profile 里往往没有我们声明的
// group.cc.bgb.tsuxray，只有卖家自己的槽位组。containerURL(...) 认的是
// **实际授予**的组，所以得先把真实组名读出来，再逐个去要容器。
//
// 全程用 CoreFoundation 不用 Objective-C（@[] 之类）—— 这样这个文件也能在
// Linux 上用 clang 单独编译检查。

#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>

// Security 私有头里的声明（签名与 Apple 的 SecTask.h 一致）
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task,
                                                CFStringRef entitlement,
                                                CFErrorRef *error);

/// 当前进程被授予的 application-groups。返回 malloc 出来的字符串数组，
/// 以 NULL 结尾（调用方负责 free，见 tsx_free_groups）。
char **tsx_entitled_groups(void) {
    char **out = malloc(sizeof(char *));
    if (out == NULL) { return NULL; }
    out[0] = NULL;

    SecTaskRef task = SecTaskCreateFromSelf(NULL);
    if (task == NULL) { return out; }

    CFTypeRef value = SecTaskCopyValueForEntitlement(
        task, CFSTR("com.apple.security.application-groups"), NULL);
    CFRelease(task);
    if (value == NULL) { return out; }
    if (CFGetTypeID(value) != CFArrayGetTypeID()) {
        CFRelease(value);
        return out;
    }

    CFIndex n = CFArrayGetCount((CFArrayRef)value);
    if (n > 0) {
        char **grown = malloc(sizeof(char *) * (size_t)(n + 1));
        if (grown != NULL) {
            CFIndex k = 0;
            for (CFIndex i = 0; i < n; i++) {
                CFTypeRef item = CFArrayGetValueAtIndex((CFArrayRef)value, i);
                if (item == NULL || CFGetTypeID(item) != CFStringGetTypeID()) { continue; }
                CFStringRef s = (CFStringRef)item;
                CFIndex len = CFStringGetMaximumSizeForEncoding(
                    CFStringGetLength(s), kCFStringEncodingUTF8) + 1;
                char *buf = malloc((size_t)len > 0 ? (size_t)len : 1);
                if (buf == NULL) { continue; }
                if (CFStringGetCString(s, buf, len, kCFStringEncodingUTF8)) {
                    grown[k++] = buf;
                } else {
                    free(buf);
                }
            }
            grown[k] = NULL;
            free(out);
            out = grown;
        }
    }
    CFRelease(value);
    return out;
}

/// 释放 tsx_entitled_groups 的结果。
void tsx_free_groups(char **groups) {
    if (groups == NULL) { return; }
    for (size_t i = 0; groups[i] != NULL; i++) { free(groups[i]); }
    free(groups);
}
