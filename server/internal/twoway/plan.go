package twoway

import (
	"errors"
	"fmt"
	"path"
	"slices"
	"strings"
)

// A conflict is sticky until both copies agree. In particular, never treat
// deletion of one of two conflicting versions as authorizing a deletion.
const conflict = "!"

type plan struct {
	send, receive, trash, conflicts []string
	remoteTrash                     []string
}

func union(a, b tree) ([]string, error) {
	seen := make(map[string]string, len(a))
	names := make([]string, 0, len(a))
	total := 0
	for _, t := range []tree{a, b} {
		for name := range t {
			key := strings.ToLower(name)
			if prev := seen[key]; prev != "" {
				if name != prev {
					return nil, fmt.Errorf("case collision: %q and %q", name, prev)
				}
				continue
			}
			total += len(name)
			if len(names) >= maxFiles || total > maxPaths {
				return nil, errors.New("combined trees exceed the file or path budget")
			}
			seen[key] = name
			names = append(names, name)
		}
	}
	for name := range seen {
		for p := path.Dir(name); p != "."; p = path.Dir(p) {
			if seen[p] != "" {
				return nil, fmt.Errorf("file and directory collision: %q", p)
			}
		}
	}
	slices.Sort(names)
	return names, nil
}

func reconcile(local, remote, base tree, diverged map[string]bool, trash bool) (plan, error) {
	names, err := union(local, remote)
	if err != nil {
		return plan{}, err
	}
	var p plan
	for _, name := range names {
		l, r, b := local[name].Hash, remote[name].Hash, base[name].Hash
		switch {
		case l == r:
			if local[name].Size != remote[name].Size {
				return plan{}, errors.New("inconsistent content lengths")
			}
		case b == conflict || diverged[name] || (l != b && r != b):
			p.conflicts = append(p.conflicts, name)
		case l == "" && trash && b != "":
			p.remoteTrash = append(p.remoteTrash, name)
		case r == "" && trash && b != "":
			p.trash = append(p.trash, name)
		case r == "" || (l != "" && r == b):
			p.send = append(p.send, name)
		default:
			p.receive = append(p.receive, name)
		}
	}
	count := len(p.trash) + len(p.remoteTrash)
	if count > 0 && (len(local) == 0 || len(remote) == 0 || count > 100 || count > 10 && count*10 > len(base)) {
		return plan{}, fmt.Errorf("bulk deletion guard: refusing %d removals, check mounts and restore missing files first", count)
	}
	return p, nil
}
