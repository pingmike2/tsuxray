module github.com/pingmike2/tsuxray/ios/core

go 1.27.5

require (
	// vendored 314.03 (see docs/ios.md)
	// yamabiko vendored at
	// v314.03. See replace below.
	github.com/AFK-in-RL/tsubasa v1.314.3
	github.com/yuin/gopher-lua v1.1.2
	golang.org/x/net v0.65.0
	golang.org/x/sys v0.51.0
)

require (
	github.com/google/btree v1.1.3 // indirect
	github.com/sagernet/gvisor v0.0.0-20260727.0-sing-box-mod.3 // indirect
	golang.org/x/crypto v0.62.0 // indirect
	golang.org/x/exp v0.0.0-20261221221335-b60be12c2001 // indirect
	golang.org/x/mobile v0.0.0-20261210021432-8278c22f72ca // indirect
	golang.org/x/mod v0.44.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/time v0.16.0 // indirect
	golang.org/x/tools v0.54.0 // indirect
)

replace github.com/AFK-in-RL/tsubasa => ./tsubasa

tool golang.org/x/mobile/cmd/gobind
