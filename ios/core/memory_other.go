//go:build !ios

package tsuxray

// availableMemory is unknown off iOS (tests and desktop builds): 0 lets
// yamabiko use its own conservative fallback limit.
func availableMemory() int64 { return 0 }
