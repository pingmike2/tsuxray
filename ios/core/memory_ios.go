//go:build ios

package tsuxray

/*
#include <os/proc.h>

static long long tsx_go_available_memory(void) {
	return (long long)os_proc_available_memory();
}
*/
import "C"

// availableMemory is what the iOS extension may still take, in bytes
// (os_proc_available_memory). yamabiko 313.70+ asks this often through
// mobile.PacketFlow.MemoryLeft so it can keep under the 50 MB jetsam limit.
func availableMemory() int64 { return int64(C.tsx_go_available_memory()) }
