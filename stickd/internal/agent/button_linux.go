//go:build linux

package agent

import "syscall"

const eviocGrab = 0x40044590

func grabEvdev(fd uintptr) error {
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, eviocGrab, 1)
	if errno != 0 {
		return errno
	}
	return nil
}

func ungrabEvdev(fd uintptr) {
	_, _, _ = syscall.Syscall(syscall.SYS_IOCTL, fd, eviocGrab, 0)
}
