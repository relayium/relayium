//go:build !darwin

package twoway

import "os"

func flushFile(f *os.File) error { return f.Sync() }
