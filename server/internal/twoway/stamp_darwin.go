package twoway

import (
	"io/fs"
	"syscall"
)

func signature(i fs.FileInfo) stamp {
	st, ok := i.Sys().(*syscall.Stat_t)
	if !ok {
		return stamp{}
	}
	return stamp{uint64(st.Dev), uint64(st.Ino), st.Ctimespec.Nano(), i.ModTime().UnixNano()}
}
