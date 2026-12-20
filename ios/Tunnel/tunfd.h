#ifndef TSX_TUNFD_H
#define TSX_TUNFD_H

/* The file descriptor of the system's adapter, or -1 when there is none. */
int tsx_utun_fd(void);

/* The memory this extension may still take, in bytes (0 near the limit). */
unsigned long long tsx_available_memory(void);

#endif
