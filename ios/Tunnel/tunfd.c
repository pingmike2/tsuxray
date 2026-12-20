#include <string.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <os/proc.h>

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

/* 这个扩展进程还能再拿多少内存（字节）。iOS 13+；到 0 附近就会被系统杀。 */
unsigned long long tsx_available_memory(void)
{
    return (unsigned long long)os_proc_available_memory();
}
