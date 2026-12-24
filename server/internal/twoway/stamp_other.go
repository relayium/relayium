//go:build !linux && !darwin

package twoway

import "io/fs"

// No reliable file-change clock available. Always compare content.
func signature(i fs.FileInfo) stamp { return stamp{Mod: i.ModTime().UnixNano()} }
