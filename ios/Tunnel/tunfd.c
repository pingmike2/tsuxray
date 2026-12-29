#include <string.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <mach/mach.h>
#include <mach/task_info.h>
#include <os/proc.h>
#include <signal.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#include "tunfd.h"

#define TSX_CTLIOCGINFO 0xc0644e03UL
#define TSX_AF_SYSTEM 32

struct tsx_ctl_info {
    uint32_t ctl_id;
    char ctl_name[96];
};

struct tsx_sockaddr_ctl {
    uint8_t sc_len;
    uint8_t sc_family;
    uint16_t ss_sysaddr;
    uint32_t sc_id;
    uint32_t sc_unit;
    uint32_t sc_reserved[5];
};

/* The system's adapter, as a packet tunnel extension sees it: a utun control
 * socket in this process. The same search Tun2SocksKit does. */
int tsx_utun_fd(void)
{
    struct tsx_ctl_info info;
    memset(&info, 0, sizeof(info));
    strncpy(info.ctl_name, "com.apple.net.utun_control", sizeof(info.ctl_name) - 1);

    for (int fd = 0; fd <= 1024; fd++) {
        struct tsx_sockaddr_ctl addr;
        socklen_t len = sizeof(addr);
        memset(&addr, 0, sizeof(addr));
        if (getpeername(fd, (struct sockaddr *)&addr, &len) != 0)
            continue;
        if (addr.sc_family != TSX_AF_SYSTEM)
            continue;
        if (info.ctl_id == 0) {
            if (ioctl(fd, TSX_CTLIOCGINFO, &info) != 0)
                continue;
        }
        if (addr.sc_id == info.ctl_id)
            return fd;
    }
    return -1;
}

/* 某个 fd 是不是系统的适配器（utun 控制 socket）。
 * 交给 Go 的是 dup 出来的一份，dup 前后都要确认它还真指着 utun。 */
int tsx_is_utun_fd(int fd)
{
    if (fd < 0) return 0;
    struct tsx_sockaddr_ctl addr;
    socklen_t len = sizeof(addr);
    memset(&addr, 0, sizeof(addr));
    if (getpeername(fd, (struct sockaddr *)&addr, &len) != 0)
        return 0;
    if (addr.sc_family != TSX_AF_SYSTEM)
        return 0;
    struct tsx_ctl_info info;
    memset(&info, 0, sizeof(info));
    if (ioctl(fd, TSX_CTLIOCGINFO, &info) != 0)
        return 0;
    return addr.sc_id == info.ctl_id;
}

/* 这个扩展进程还能再拿多少内存（字节）。iOS 13+；到 0 附近就会被系统杀。 */
unsigned long long tsx_available_memory(void)
{
    return (unsigned long long)os_proc_available_memory();
}

/* 致命信号（Go 的 fatal error 会 abort -> SIGABRT）时写一行到 path，
 * 让 App 在连接掉线后能读到"扩展是崩了"而不是被系统杀。 */
static char tsx_crash_path[512];

static void tsx_crash_handler(int sig)
{
    int fd = open(tsx_crash_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        char buf[64];
        int n = snprintf(buf, sizeof buf, "signal %d", sig);
        if (n > 0) write(fd, buf, (size_t)n);
        close(fd);
    }
    _exit(128 + sig);
}

void tsx_install_crash_handler(const char *path)
{
    strncpy(tsx_crash_path, path, sizeof(tsx_crash_path) - 1);
    tsx_crash_path[sizeof(tsx_crash_path) - 1] = '\0';
    /* 只接 SIGABRT：Go 的 fatal error（含 out of memory）走 abort。
     * SIGSEGV/SIGBUS 归 Go 运行时（栈增长靠它），不能抢。 */
    signal(SIGABRT, tsx_crash_handler);
}

/* 把 stderr 指到 path：Go 的 panic / fatal error / out of memory 全部打印在 fd 2，
 * 扩展里默认丢掉，重定向后 App 能读到。 */
void tsx_capture_stderr(const char *path)
{
    FILE *f = freopen(path, "w", stderr);
    if (f) setvbuf(f, NULL, _IONBF, 0);
}

/* 本进程当前的真实内存足迹（字节）——jetsam 看的是这个数，不是 RSS。 */
unsigned long long tsx_footprint(void)
{
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS)
        return 0;
    return (unsigned long long)info.phys_footprint;
}

/* 一条立刻落盘、不被缓冲的痕迹（崩溃/被杀也能留下来）。
 * 只用 open/write/close，不碰 stdio，任何线程调都安全。 */
void tsx_trace(const char *path, const char *text)
{
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return;
    /* 长时间挂着 VPN 时心跳会一直追加：超过 512KB 就从头写，避免无限增长
     * （也避免 App 出错时 traceTail() 把整个大文件读进内存）。 */
    struct stat st;
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 512 * 1024) {
        ftruncate(fd, 0);
        lseek(fd, 0, SEEK_SET);
    }
    char stamp[32];
    time_t now = time(NULL);
    struct tm tm;
    gmtime_r(&now, &tm);
    int n = snprintf(stamp, sizeof stamp, "%02d:%02d:%02d ", tm.tm_hour, tm.tm_min, tm.tm_sec);
    if (n > 0) write(fd, stamp, (size_t)n);
    write(fd, text, strlen(text));
    write(fd, "\n", 1);
    close(fd);
}
