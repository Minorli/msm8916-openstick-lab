//go:build !linux

package agent

func grabEvdev(fd uintptr) error { return nil }
func ungrabEvdev(fd uintptr)     {}
