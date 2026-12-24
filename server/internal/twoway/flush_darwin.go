package twoway

import (
	"os"
	"runtime"
	"syscall"
)

// On Darwin File.Sync requests a drive-wide F_FULLFSYNC. Flush each verified
// staging file with fsync and reserve the full device barrier for the index
// commit after the transfer. All staged files live on the index volume.
func flushFile(f *os.File) error {
	defer runtime.KeepAlive(f)
	for {
		err := syscall.Fsync(int(f.Fd()))
		if err != syscall.EINTR {
			return err
		}
	}
}
