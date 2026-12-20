#ifndef TSX_TUNFD_H
#define TSX_TUNFD_H

/* The file descriptor of the system's adapter, or -1 when there is none. */
int tsx_utun_fd(void);

/* The memory this extension may still take, in bytes (0 near the limit). */
unsigned long long tsx_available_memory(void);

/* Records a fatal signal at path (so the app can say the extension crashed). */
void tsx_install_crash_handler(const char *path);

/* Nonzero when fd is the system's utun control socket. */
int tsx_is_utun_fd(int fd);

/* Redirects the extension's stderr to path (Go's panics are printed there). */
void tsx_capture_stderr(const char *path);

/* The process's current real memory footprint, in bytes. */
unsigned long long tsx_footprint(void);

/* Appends one stamped line to path, flushed immediately (survives a kill). */
void tsx_trace(const char *path, const char *text);

#endif
