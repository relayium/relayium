package xfer

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"

	"github.com/relayium/relayium/internal/inboxsend/sendlock"
	"github.com/relayium/relayium/internal/termtext"
)

// refuse reports a structural refusal to an already-authorized sender as a
// MsgError frame, and returns the same error for the receiver's own console.
// The frame is best-effort: the local error stands even if the peer is gone.
//
// Only call this AFTER the transport has authorized the peer. An unauthorized
// connection is closed without a word — it learns nothing about this host.
func refuse(w io.Writer, code string, err error) error {
	_ = WriteJSON(w, MsgError, WireError{Code: code, Msg: err.Error()})
	return err
}

type RecvOpts struct {
	NoResume    bool
	AllowDelete bool // sync mode: honor a Hello.Delete mirror request
	// Only the direct listener supplies these, after fingerprint authorization.
	CheckpointDir  string
	CheckpointPeer string
	// AllowSync authorizes the peer's Hello.Sync request against this
	// destination: skipping unchanged files, resuming into an existing file,
	// preserving the source mtime, and replacing a file that is already here.
	//
	// It is a property of the local invocation, never of the peer, so a peer's
	// own flag can never widen what this side permits. `serve` and the `__recv`
	// helper set it; `receive` and `pull` do not.
	AllowSync bool
	// CreateDestDir lets Receive create destDir itself (and any missing
	// parents) when it does not exist yet, the way zero-dependency push's
	// `mkdir -p` does. It happens once, only after the wire version, the
	// manifest, any sync request and the no-clobber preflight have all been
	// accepted, and only for a manifest that names at least one file.
	//
	// Like AllowSync it is a property of the local invocation, never of the
	// peer: destDir is always the local caller's own argument. `receive`,
	// `pull` and the `__recv` helper set it. `serve` does not, because its
	// --dir was verified at startup and a directory that has since vanished
	// may be an unmounted volume that must not be recreated underneath.
	CreateDestDir bool
	// Progress, when set, observes each file's body as it arrives. It is the
	// receiving twin of SendOpts.Progress and is called the same way: from
	// Receive's own goroutine, one file at a time in manifest order, once per
	// chunk read from the peer, with received cumulative within that file and
	// total the manifest size. A resumed file therefore starts at its offset,
	// not at 0 (at 0 when the prefix proof fails and the whole file is taken),
	// and the last call for a file has received == total. An empty file and a
	// file sync skipped are never reported. Chunk sizes are the transport's and
	// are not part of the contract.
	//
	// A call means the staging file and the running hash have accepted those
	// bytes. It does NOT mean the file is verified or installed: received ==
	// total comes before the sender's hash is compared, so a file that then
	// fails is still listed in Report.Failed.
	//
	// It is purely observational: it cannot fail, shorten or reorder a write,
	// and nil means no reporting and exactly the behaviour without the field.
	Progress func(path string, received, total int64)
}

// Receive accepts a pushed batch into destDir. It reads the manifest, reports
// resume state for any partial files already on disk, then writes each file,
// verifying SHA-256.
func Receive(rw io.ReadWriter, destDir string, opts RecvOpts) (Report, error) {
	hello, _, err := readHello(rw)
	if err != nil {
		return Report{}, err
	}
	return receiveV1(rw, hello, destDir, opts)
}

// readHello reads the first frame of a transfer as a Hello, returning its
// frame type too (the v1 body has never checked it; the stream dispatch in
// ReceiveAny does).
func readHello(r io.Reader) (Hello, MsgType, error) {
	var hello Hello
	t, err := ReadJSON(r, &hello)
	return hello, t, err
}

// receiveV1 is the body of Receive after its Hello was read: the v1 push and
// sync protocol, exactly as Receive has always run it.
func receiveV1(rw io.ReadWriter, hello Hello, destDir string, opts RecvOpts) (Report, error) {
	return receiveManifest(rw, hello, destDir, opts, false)
}

func receiveManifest(rw io.ReadWriter, hello Hello, destDir string, opts RecvOpts, pagingAgreed bool) (Report, error) {
	if hello.Version != WireVersion {
		return Report{}, fmt.Errorf("unsupported wire version %d", hello.Version)
	}
	var m Manifest
	var err error
	paged := hello.ManifestFiles != 0
	limit := maxManifestFiles
	if paged {
		if !pagingAgreed || !hello.Sync || !opts.AllowSync || !hello.ContentCheck {
			return Report{}, refuse(rw, ErrCodeProtocol, errors.New("large sync requires content checking and negotiated paging"))
		}
		m, err = readManifestPages(rw, hello.ManifestFiles)
		limit = MaxSyncFiles
	} else {
		_, err = ReadJSON(rw, &m)
	}
	if err == nil {
		err = validateManifestLimit(destDir, m, limit)
	}
	if err != nil {
		// The manifest cap is a structural refusal the sender can act on (split
		// the batch), and by this point the peer is already authorized by the
		// transport, so telling it why is safe. Every other validation failure
		// stays silent: those messages quote manifest content and only a
		// malformed or hostile manifest reaches them.
		if errors.Is(err, errManifestTooLarge) {
			return Report{}, refuse(rw, ErrCodeManifestTooLarge, err)
		}
		return Report{}, err
	}
	// Hello.Sync asks to replace; AllowSync is this side's answer. An
	// unauthorized sync fails closed for the whole transfer — before any resume
	// offer and any byte of body — rather than downgrading silently. Past this
	// point `sync` carries the authorization to every operation that can replace.
	if hello.Sync && !opts.AllowSync {
		return Report{}, refuse(rw, ErrCodeSyncNotAllowed,
			errors.New("this receiver does not accept sync: it never replaces files that are already here"))
	}
	sync := hello.Sync && opts.AllowSync
	// Content checking is a sync feature. The sender's announcement is honoured
	// only together with an authorized sync, and only with a digest on every
	// entry: a content-checked manifest without one is malformed, and guessing
	// would turn the check back into the size+mtime rule it replaces.
	contentCheck := sync && hello.ContentCheck
	if contentCheck {
		if err := checkManifestDigests(m); err != nil {
			return Report{}, refuse(rw, ErrCodeProtocol, err)
		}
	}
	if hello.Preflight {
		return receivePreflight(rw, hello, m, sync, destDir, opts)
	}

	// A one-shot receive must never silently replace files already owned by the
	// user. `sync` is the explicit overwrite/mirror operation; ordinary push
	// refuses collisions before telling the sender to stream any bytes.
	if !sync {
		for _, f := range m.Files {
			dest, err := safeJoin(destDir, f.Path)
			if err != nil {
				return Report{}, err
			}
			if _, err := os.Lstat(dest); err == nil {
				// The relative manifest path is the sender's own name for the
				// file, so it discloses nothing to echo it; the absolute receive
				// path would. It is still the sender's text on THIS terminal, so
				// it is made terminal-safe.
				return Report{}, refuse(rw, ErrCodeDestinationExists,
					fmt.Errorf("destination already exists: %s (use `sync` to replace, or remove it on the receiver)", termtext.Safe(f.Path)))
			} else if !os.IsNotExist(err) {
				return Report{}, err
			}
		}
	}

	// Every refusal above has had its chance, so this is the first effect the
	// transfer may have on this filesystem. A failure ends the transfer here,
	// before any frame goes back: the peer learns only that the stream ended,
	// and the cause stays on this side's own error output.
	if opts.CreateDestDir && len(m.Files) > 0 {
		if err := createDestRoot(destDir); err != nil {
			return Report{}, err
		}
	}

	rs := ResumeState{}
	var checkpoint *syncCheckpoint
	checkpointIndex := -1
	switch {
	case contentCheck:
		// Skip is decided by content even with --no-resume: skipping a file
		// that is already identical is not resuming one. Resume offers are
		// withheld as before.
		if !opts.NoResume && hello.ResumeProof {
			checkpoint, err = openSyncCheckpoint(opts.CheckpointDir, opts.CheckpointPeer, destDir, m)
			if errors.Is(err, sendlock.ErrLocked) {
				return Report{}, refuse(rw, ErrCodeSyncBusy, errors.New("the receiver is still using this sender's checkpoint; wait for its active sync to finish or its stalled session to time out"))
			}
			if err != nil {
				_ = refuse(rw, ErrCodeWriteFailed, errors.New("the receiver could not open its sync checkpoint; check its serve log"))
				return Report{}, fmt.Errorf("open sync checkpoint: %w", err)
			}
			defer checkpoint.close()
		}
		var progress func(int) error
		if hello.SyncProgress {
			progress = syncCheckReporter(rw, len(m.Files))
		}
		rs, err = contentSyncStateFor(destDir, m, progress)
		if err != nil {
			return Report{}, err
		}
		if progress != nil && len(m.Files) > 0 {
			if err := progress(len(m.Files)); err != nil {
				return Report{}, err
			}
		}
		if opts.NoResume {
			rs.Entries = nil
		} else {
			checkpointIndex = checkpoint.offer(m, &rs)
		}
	case sync && !opts.NoResume:
		rs = syncStateFor(destDir, m)
	case !opts.NoResume:
		rs = resumeStateFor(destDir, m)
	}
	// An offset merges bytes already on this disk into the result, so it is only
	// offered to a sender that will prove they are a prefix of what it is sending
	// and restart from 0 when they are not. A sender that cannot do both gets the
	// whole file: that costs bandwidth, never correctness. Skip (same size AND
	// mtime) merges nothing and needs no proof.
	if !hello.ResumeProof {
		rs.Entries = nil
	}
	rs.ResumeProof = hello.ResumeProof
	if err := WriteJSON(rw, MsgResume, rs); err != nil {
		return Report{}, err
	}
	resumeOffsets := make(map[int]int64, len(rs.Entries))
	for _, entry := range rs.Entries {
		resumeOffsets[entry.Index] = entry.Have
	}
	skipped := make(map[int]struct{}, len(rs.Skip))
	for _, index := range rs.Skip {
		skipped[index] = struct{}{}
	}
	expectedIndices := make([]int, 0, len(m.Files)-len(rs.Skip))
	for index := range m.Files {
		if _, ok := skipped[index]; !ok {
			expectedIndices = append(expectedIndices, index)
		}
	}

	var rep Report
	var res Result
	res.OK = true
	for k, expectedIndex := range expectedIndices {
		var fs FileStart
		frameType, err := ReadJSON(rw, &fs)
		if err != nil {
			return rep, err
		}
		if paged && frameType != MsgFileStart {
			return rep, fmt.Errorf("expected file start, got frame type %d", frameType)
		}
		// fs.Index is peer-controlled; reject out-of-range values before indexing
		// so a malicious/buggy sender can't panic the receiver (and, under serve,
		// take down the whole daemon).
		if fs.Index < 0 || fs.Index >= len(m.Files) {
			return rep, fmt.Errorf("file index %d out of range [0,%d)", fs.Index, len(m.Files))
		}
		if fs.Index != expectedIndex {
			return rep, fmt.Errorf("file %d arrived out of manifest order at position %d (want %d)", fs.Index, k, expectedIndex)
		}
		f := m.Files[fs.Index]
		expectedOffset := resumeOffsets[fs.Index]
		if fs.Offset != expectedOffset {
			return rep, fmt.Errorf("file offset %d does not match negotiated offset %d for %q", fs.Offset, expectedOffset, f.Path)
		}
		dest, err := safeJoin(destDir, f.Path)
		if err != nil {
			return rep, err
		}
		offset := fs.Offset
		prefix := dest
		if checkpointIndex == fs.Index {
			prefix = filepath.Join(checkpoint.dir, checkpoint.active)
		}
		if hello.ResumeProof && offset > 0 {
			// Bytes that are not a prefix of the file being sent (an ordinary edit
			// that made the file longer looks exactly like this) would fail
			// verification on this run and every retry after it. Take the whole
			// file instead: one bounded resend, decided before any body byte is
			// read, still installed only after it verifies.
			//
			// Redefining a negotiated offset is the receiver's move alone — a
			// receiver without this protocol rejects an offset it did not offer.
			resume := prefixMatches(prefix, offset, fs.PrefixSHA256)
			if err := WriteJSON(rw, MsgResumeVerdict, ResumeVerdict{Index: fs.Index, Resume: resume}); err != nil {
				return rep, err
			}
			if !resume {
				offset = 0
			}
		}
		want := ""
		if contentCheck {
			want = f.SHA256
		}
		var fileCheckpoint *syncCheckpoint
		// Don't replace a checkpoint we already offered for a later file.
		if f.Size >= minSyncCheckpointSize && (checkpointIndex < 0 || fs.Index >= checkpointIndex) {
			fileCheckpoint = checkpoint
		}
		ok, err := receiveOneFileChecked(rw, destDir, dest, f, offset, sync, want, opts.Progress, fileCheckpoint, prefix)
		if err != nil {
			return rep, err
		}
		if !ok {
			res.OK = false
			rep.Failed = append(rep.Failed, f.Path)
			if paged {
				res.FailedIndices = append(res.FailedIndices, fs.Index)
			}
			continue
		}
		rep.Files++
		rep.Bytes += f.Size
	}

	if paged && hello.Delete && opts.AllowDelete && !res.OK {
		rep.DeleteDenied = true
		rep.DeleteRefusedReason = "one or more files failed verification or could not be installed"
	} else if hello.Delete && opts.AllowDelete && len(m.Files) == 0 {
		// Refuse a mirror-delete driven by an EMPTY manifest — it would wipe the
		// entire destination. The sync client already refuses --delete with an
		// empty source, but a malicious/buggy peer can send Delete=true with a
		// zero-file manifest straight to an --allow-delete listener, so enforce the
		// same guard on the receiver.
		rep.DeleteDenied = true
		rep.DeleteRefusedReason = "the manifest contains no files"
	} else if hello.Delete && opts.AllowDelete {
		// Best-effort mirror delete; a failure here doesn't undo the files that
		// already landed, so it does not fail the transfer. It is scoped to the
		// manifest's own top-level roots (see deleteExtras) and refuses outright
		// when no such scope can be derived.
		//
		// Refused and half-done are different outcomes and must not be reported
		// as the same thing: an operator who reads "nothing was deleted" after
		// files were in fact removed would be misled about their own data.
		if n, err := deleteExtras(destDir, m); err != nil {
			if n == 0 {
				rep.DeleteDenied = true
				rep.DeleteRefusedReason = err.Error()
			} else {
				rep.DeletePartial = fmt.Sprintf("removed %d stale file(s), then stopped: %v", n, err)
			}
		}
	} else if hello.Delete {
		rep.DeleteDenied = true
	}
	// Surface a denied delete to the sender too (spec §8 "both ends"), not
	// just the receiver's local Report.
	res.DeleteDenied = hello.Delete && !opts.AllowDelete
	// A content-checking sender also learns whether a permitted delete was
	// refused or stopped part-way (no receiver text, just the outcome). An older
	// sender's Result keeps its exact original shape.
	if hello.ContentCheck {
		res.DeleteRefused = hello.Delete && opts.AllowDelete && rep.DeleteRefusedReason != ""
		res.DeletePartial = rep.DeletePartial != ""
	}

	if !paged {
		res.Failed = rep.Failed
	}
	return rep, WriteJSON(rw, MsgResult, res)
}

// receivePreflight answers a strict sender's capability question (see
// Hello.Preflight) and then runs the real transfer that follows on the same
// connection. The question itself must change nothing, so anything but an
// authorized content-checked sync with no Delete and an empty manifest is a
// protocol error; and the real Hello may not be another preflight or a stream.
// Every trust decision (AllowSync, AllowDelete, the wire version) is made again
// on the real Hello by receiveV1 itself.
func receivePreflight(rw io.ReadWriter, hello Hello, m Manifest, sync bool, destDir string, opts RecvOpts) (Report, error) {
	if !sync || !hello.ContentCheck || hello.Delete || hello.ManifestFiles != 0 || len(m.Files) != 0 {
		return Report{}, refuse(rw, ErrCodeProtocol, errors.New("protocol error: a preflight must be an empty content-checked sync without delete"))
	}
	if err := WriteJSON(rw, MsgResume, ResumeState{ContentCheck: true, Preflight: true, DeleteReport: true, PagedManifest: hello.PagedManifest}); err != nil {
		return Report{}, err
	}
	next, t, err := readHello(rw)
	if err != nil {
		return Report{}, err
	}
	if t != MsgHello || next.Preflight || next.Stream {
		return Report{}, refuse(rw, ErrCodeProtocol, errors.New("protocol error: a preflight must be followed by one ordinary hello"))
	}
	return receiveManifest(rw, next, destDir, opts, hello.PagedManifest)
}

// receiveOneFile streams one manifest entry into a temporary staging file,
// verifies it against the sender's hash and installs it. Staging carries the
// source's own permission bits (see writeFileBody), so "temporary" is about its
// lifetime, not about it being unreadable to others.
//
// It owns that staging file on EVERY exit path, including the reads between a
// complete body and a verified install: unverified content must never outlive
// the transfer. Only the staging file this call created is removed; a file the
// receiving user already had is never touched by the cleanup.
//
// ok=false with a nil error is ONE failed file, not a failed transfer.
func receiveOneFile(rw io.ReadWriter, base, dest string, f FileEntry, offset int64, replace bool, progress func(path string, received, total int64)) (ok bool, err error) {
	return receiveOneFileChecked(rw, base, dest, f, offset, replace, "", progress, nil, dest)
}

// receiveOneFileChecked is receiveOneFile with wantDigest: when set (a
// content-checked sync) it is the manifest's SHA-256 for this file, and the
// installed body must match it, not only the hash the sender computed while
// streaming. A source edited after the manifest was built is streamed and
// hashed consistently by the sender, so only this comparison stops a body that
// differs from what the manifest -- and the skip decisions made on it --
// described.
func receiveOneFileChecked(rw io.ReadWriter, base, dest string, f FileEntry, offset int64, replace bool, wantDigest string, progress func(path string, received, total int64), checkpoint *syncCheckpoint, prefix string) (ok bool, err error) {
	// The sender streams f.Size-offset bytes whether or not they can be written
	// here -- it learns about a failed file only from the final result. So the body
	// is fenced off, and whatever writeFileBody left unread is drained before the
	// next frame is parsed. Without the drain a file refused BEFORE its first byte
	// (a symlinked destination, an unwritable directory) left its whole content in
	// the stream, and the FileHash read below parsed file bytes as a frame header:
	// "frame payload too large: 1869881441" was the text "ot a", and one refused
	// file became a failed transfer.
	body := &io.LimitedReader{R: rw, N: f.Size - offset}
	var sum, staged string
	var werr error
	if checkpoint == nil {
		sum, staged, werr = writeFileBody(body, base, dest, f, offset, progress)
	} else {
		sum, werr = checkpoint.write(body, f, prefix, offset, progress)
	}
	installed := false
	defer func() {
		if staged != "" && !installed {
			_ = os.Remove(staged)
		}
	}()
	if werr != nil && body.N > 0 {
		// A read error here is the stream's, not the file's: it ends the transfer.
		if _, err := io.Copy(io.Discard, body); err != nil {
			return false, err
		}
		if body.N > 0 {
			return false, io.ErrUnexpectedEOF
		}
	}

	var fh FileHash
	if _, err := ReadJSON(rw, &fh); err != nil {
		return false, err
	}
	if werr != nil || fh.SHA256 != sum {
		if werr == nil && checkpoint != nil {
			_ = checkpoint.discard()
		}
		return false, nil
	}
	if wantDigest != "" && sum != wantDigest {
		if checkpoint != nil {
			_ = checkpoint.discard()
		}
		return false, nil
	}
	if checkpoint != nil {
		err = checkpoint.install(base, dest, f)
	} else {
		err = installStaged(staged, dest, replace)
	}
	if err != nil {
		return false, nil
	}
	installed = true
	if replace {
		// Preserve the source mtime so a later sync can skip this file.
		tm := time.Unix(f.ModTime, 0)
		_ = os.Chtimes(dest, tm, tm)
	}
	return true, nil
}

// prefixMatches reports whether the first n bytes of path hash to want. Any
// problem — gone, shortened, unreadable, no proof offered — answers false,
// because the safe answer is always "send the whole file".
//
// It re-reads a prefix writeFileBody reads again: the answer must be known
// before any body byte is accepted, and a local read is the cheap half of a
// transfer that would otherwise fail and be retried in full.
func prefixMatches(path string, n int64, want string) bool {
	if want == "" || n <= 0 {
		return false
	}
	// writeFileBody refuses a symlinked destination; never read through one here
	// either, so this check can't become a way to ask about a file outside it.
	if info, err := os.Lstat(path); err != nil || info.Mode()&os.ModeSymlink != 0 {
		return false
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.CopyN(h, f, n); err != nil {
		return false
	}
	return hex.EncodeToString(h.Sum(nil)) == want
}

// installStaged atomically installs a verified file. Sync is an explicit
// replacement operation. Ordinary receive uses a hard link so a destination
// created after preflight wins the race and is never overwritten.
func installStaged(staged, dest string, allowReplace bool) error {
	if allowReplace {
		return os.Rename(staged, dest)
	}
	if err := os.Link(staged, dest); err != nil {
		return err
	}
	// The no-clobber install is complete once the hard link exists. Cleanup of
	// the private staging name is best-effort: reporting a failed transfer here
	// would be false (and could prompt a resend) even though the verified
	// destination is already durable and visible.
	_ = os.Remove(staged)
	return nil
}

const maxManifestFiles = 1000
const maxManifestPathBytes = 4096

// errManifestTooLarge marks the one validation failure the receiver reports back
// to an authorized sender: it is structural, actionable (split the batch) and
// says nothing about the manifest's contents or the receiver's filesystem.
var errManifestTooLarge = errors.New("manifest contains too many files")

func validateManifest(destDir string, m Manifest) error {
	return validateManifestLimit(destDir, m, maxManifestFiles)
}

func validateManifestLimit(destDir string, m Manifest, limit int) error {
	if len(m.Files) > limit {
		return fmt.Errorf("%w: %d (this receiver accepts at most %d per transfer)", errManifestTooLarge, len(m.Files), limit)
	}
	seen := make(map[string]struct{}, len(m.Files))
	var total int64
	for i, f := range m.Files {
		if f.Path == "" || len([]byte(f.Path)) > maxManifestPathBytes {
			return fmt.Errorf("invalid manifest path at index %d", i)
		}
		if f.Size < 0 || total > math.MaxInt64-f.Size {
			return fmt.Errorf("invalid manifest size at index %d", i)
		}
		total += f.Size
		if privateSyncPath(f.Path) {
			return fmt.Errorf("refusing private two-way state at index %d", i)
		}
		p, err := safeJoin(destDir, f.Path)
		if err != nil {
			return err
		}
		key := destKey(p)
		if _, ok := seen[key]; ok {
			return fmt.Errorf("duplicate destination in manifest: %q", f.Path)
		}
		seen[key] = struct{}{}
	}
	return nil
}

// manifestRel maps a manifest path onto the destDir-relative path safeJoin would
// actually write it to, so the delete scope and the write path can never
// disagree. It mirrors safeJoin's normalisation ("../x" clamps to "x"), and
// reports false for anything that names no file under destDir at all.
func manifestRel(p string) (string, bool) {
	clean := filepath.Clean(string(filepath.Separator) + filepath.FromSlash(p))
	rel := strings.TrimPrefix(clean, string(filepath.Separator))
	if rel == "" || rel == "." {
		return "", false
	}
	return rel, true
}

// foldDestPaths reports whether this platform's filesystem treats "Site" and
// "site" as the same name. runtime.GOOS is a compile-time constant, so this is
// too — it is the single place the fold decision is made.
const foldDestPaths = runtime.GOOS == "darwin" || runtime.GOOS == "windows"

// destKey canonicalises a destination path into the key every comparison in the
// mirror uses: the manifest's duplicate check, the set of files to keep, and the
// paths WalkDir reports off disk.
//
// They MUST agree. The manifest says "Site/index.html" and the directory on a
// case-insensitive filesystem is "site/", so a raw string compare finds the
// wanted file missing from the want set and deletes the very file the transfer
// just wrote. Case-folding on one side only is worse than not folding at all.
func destKey(path string) string { return destKeyFold(path, foldDestPaths) }

// destKeyFold is destKey with the platform decision passed in, so both branches
// are executable in a test on any OS — the case-insensitive branch is the one
// that can lose data, and it must not be reachable only on a Mac.
func destKeyFold(path string, fold bool) string {
	key := filepath.Clean(path)
	if fold {
		key = strings.ToLower(key)
	}
	return key
}

// deleteScope is the bounded region of destDir a mirror-delete may touch: the
// top-level roots the accepted manifest actually represents, never the whole
// receive directory.
//
// `sync ./a ./b host` sends "a/..." and "b/...", so it may prune stale files
// inside a/ and b/ — and must leave every unrelated sibling under --dir alone,
// including another source's tree. A single-file root ("notes.txt") scopes only
// that one file, which the manifest keeps by definition, so it deletes nothing.
type deleteScope struct {
	dirRoots []string        // destDir-relative top-level directories in scope
	want     map[string]bool // destDir-relative paths the manifest keeps
}

// deleteScopeFor derives the scope from validated manifest paths, fail-closed:
// an unusable path, an empty scope, or a root claimed as both a file and a
// directory returns an error and no deletion happens at all.
//
// The root maps are keyed by destKey for the same reason want is: on a
// case-insensitive filesystem "Site/a" and "site/b" name ONE directory, so
// keying them raw would walk it twice (the second pass removing files the first
// already did, turning a clean mirror into a reported partial delete) and would
// miss a "Notes" file colliding with a "notes/" directory. The value keeps the
// first-seen spelling, because that is what gets joined onto a real path.
func deleteScopeFor(m Manifest) (deleteScope, error) {
	sc := deleteScope{want: make(map[string]bool, len(m.Files))}
	fileRoots := make(map[string]bool)
	dirRoots := make(map[string]string) // canonical key -> on-disk spelling
	for _, f := range m.Files {
		rel, ok := manifestRel(f.Path)
		if !ok {
			return deleteScope{}, fmt.Errorf("the manifest contains a path that names no destination file (%q)", f.Path)
		}
		sc.want[destKey(rel)] = true
		root, rest, nested := strings.Cut(rel, string(filepath.Separator))
		if root == "" {
			return deleteScope{}, fmt.Errorf("the manifest contains a path with no top-level name (%q)", f.Path)
		}
		if nested && rest != "" {
			if _, dup := dirRoots[destKey(root)]; !dup {
				dirRoots[destKey(root)] = root
			}
		} else {
			fileRoots[destKey(root)] = true
		}
	}
	for key, root := range dirRoots {
		if fileRoots[key] {
			// The same name cannot be both a file and a directory on disk, so
			// the scope is ambiguous. Refuse rather than guess.
			return deleteScope{}, fmt.Errorf("the manifest claims %q as both a file and a directory", root)
		}
		sc.dirRoots = append(sc.dirRoots, root)
	}
	if len(fileRoots) == 0 && len(dirRoots) == 0 {
		return deleteScope{}, errors.New("the manifest yields no top-level root to mirror")
	}
	sort.Strings(sc.dirRoots) // deterministic order for tests and logs
	return sc, nil
}

// deleteExtras removes regular files that are inside one of the manifest's
// top-level directory roots but absent from the manifest, then prunes
// directories left empty inside those same roots. Everything else under destDir
// — an unrelated sibling tree, a root the manifest does not name, destDir itself
// — is out of scope and untouched. Returns files removed.
func deleteExtras(destDir string, m Manifest) (int, error) {
	if privateSyncPath(destDir) {
		return 0, errors.New("refusing deletion inside private sync history")
	}
	sc, err := deleteScopeFor(m)
	if err != nil {
		return 0, err
	}
	var files []string
	for _, root := range sc.dirRoots {
		rootDir, err := safeJoin(destDir, filepath.ToSlash(root))
		if err != nil {
			return 0, err
		}
		if fi, err := os.Lstat(rootDir); err != nil || !fi.IsDir() {
			// Absent (nothing to prune) or not a directory (not ours to mirror).
			continue
		}
		err = filepath.WalkDir(rootDir, func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if strings.EqualFold(d.Name(), ".relayium-sync") {
				return errors.New("refusing deletion under a paired directory")
			}
			if d.IsDir() || !d.Type().IsRegular() {
				return nil
			}
			rel, err := filepath.Rel(destDir, p)
			if err != nil {
				return err
			}
			if !sc.want[destKey(rel)] {
				files = append(files, p)
			}
			return nil
		})
		if err != nil {
			return 0, err
		}
	}
	n := 0
	for _, p := range files {
		if err := os.Remove(p); err != nil {
			return n, err
		}
		n++
	}
	for _, root := range sc.dirRoots {
		rootDir, err := safeJoin(destDir, filepath.ToSlash(root))
		if err != nil {
			return n, err
		}
		pruneEmptyDirs(rootDir)
	}
	return n, nil
}

// pruneEmptyDirs removes empty subdirectories under root (root itself is kept,
// so a mirrored root survives even when the transfer emptied it).
func pruneEmptyDirs(root string) {
	var dirs []string
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err == nil && d.IsDir() {
			dirs = append(dirs, p)
		}
		return nil
	})
	// Deepest first so a parent can empty after its children go.
	for i := len(dirs) - 1; i >= 0; i-- {
		if dirs[i] == root {
			continue
		}
		os.Remove(dirs[i]) // fails harmlessly if not empty
	}
}

// resumeStateFor inspects destDir and returns, for each manifest file that has
// a partial (non-empty, shorter-than-declared) copy on disk, the number of
// bytes already present, so the sender can resume from that offset. The
// end-to-end SHA-256 check still validates the merged result.
func resumeStateFor(destDir string, m Manifest) ResumeState {
	var rs ResumeState
	for i, f := range m.Files {
		dest, err := safeJoin(destDir, f.Path)
		if err != nil {
			continue
		}
		info, err := os.Stat(dest)
		if err != nil {
			continue // absent → full send
		}
		if info.Size() > 0 && info.Size() < f.Size {
			rs.Entries = append(rs.Entries, ResumeEntry{Index: i, Have: info.Size()})
		}
	}
	return rs
}

// syncStateFor is resumeStateFor plus skip detection: a manifest file whose
// on-disk copy matches by size and modification time is skipped (not sent).
func syncStateFor(destDir string, m Manifest) ResumeState {
	var rs ResumeState
	for i, f := range m.Files {
		dest, err := safeJoin(destDir, f.Path)
		if err != nil {
			continue
		}
		info, err := os.Stat(dest)
		if err != nil {
			continue // absent → full send
		}
		if info.Size() == f.Size && info.ModTime().Unix() == f.ModTime {
			rs.Skip = append(rs.Skip, i)
			continue
		}
		if info.Size() > 0 && info.Size() < f.Size {
			rs.Entries = append(rs.Entries, ResumeEntry{Index: i, Have: info.Size()})
		}
	}
	return rs
}

// recvProgress feeds RecvOpts.Progress. writeFileBody places it LAST in the body
// MultiWriter, so it sees a chunk only after the staging file and the hash have
// both accepted it, and it always reports the full length with no error: it can
// observe the body, never change what is written, hashed or verified.
type recvProgress struct {
	fn       func(path string, received, total int64)
	path     string
	received int64
	total    int64
}

func (p *recvProgress) Write(b []byte) (int, error) {
	p.received += int64(len(b))
	p.fn(p.path, p.received, p.total)
	return len(b), nil
}

// writeFileBody reads exactly f.Size-offset bytes from rw, writes them at the
// given offset in dest, and returns the SHA-256 (hex) of the full file. progress
// may be nil (see RecvOpts.Progress); the resumed prefix, copied from this disk
// rather than received, is where its count starts and is not itself reported.
func writeFileBody(rw io.Reader, base, dest string, f FileEntry, offset int64, progress func(path string, received, total int64)) (string, string, error) {
	dir := filepath.Dir(dest)
	if info, err := os.Lstat(dest); err == nil && info.Mode()&os.ModeSymlink != 0 {
		return "", "", fmt.Errorf("refusing symlink destination %q", dest)
	} else if err != nil && !os.IsNotExist(err) {
		return "", "", err
	}
	// Defense in depth beyond safeJoin's lexical check and the leaf O_NOFOLLOW: a
	// pre-planted symlinked *directory* under destDir could still redirect the
	// write outside it. mkdirAllWithin verifies the deepest existing ancestor
	// stays within destDir BEFORE MkdirAll can follow it (a symlink must already
	// exist to be followed); the post-create ensureWithin is the backstop.
	if err := mkdirAllWithin(base, dir); err != nil {
		return "", "", err
	}
	if err := ensureWithin(base, dir); err != nil {
		return "", "", err
	}
	out, err := os.CreateTemp(dir, ".relayium-recv-*")
	if err != nil {
		return "", "", err
	}
	staged := out.Name()
	keep := false
	defer func() {
		_ = out.Close()
		if !keep {
			_ = os.Remove(staged)
		}
	}()
	// Mode is peer-controlled. Preserve only ordinary rwx permission bits;
	// never install setuid/setgid/sticky or other special mode flags.
	if err := out.Chmod(os.FileMode(f.Mode) & os.ModePerm); err != nil {
		return "", "", err
	}

	h := sha256.New()
	if offset > 0 {
		existing, err := os.Open(dest)
		if err != nil {
			return "", "", err
		}
		prefix := io.MultiWriter(out, h)
		if _, err := io.CopyN(prefix, existing, offset); err != nil {
			existing.Close()
			return "", "", err
		}
		existing.Close()
	}
	mw := io.MultiWriter(out, h)
	if progress != nil {
		mw = io.MultiWriter(out, h, &recvProgress{fn: progress, path: f.Path, received: offset, total: f.Size})
	}
	if _, err := io.CopyN(mw, rw, f.Size-offset); err != nil {
		return "", "", err
	}
	if err := out.Sync(); err != nil {
		return "", "", err
	}
	if err := out.Close(); err != nil {
		return "", "", err
	}
	keep = true
	return hex.EncodeToString(h.Sum(nil)), staged, nil
}

// safeJoin joins a relative manifest path onto destDir, rejecting any path that
// escapes destDir (defends against a malicious/buggy manifest with "..").
func safeJoin(destDir, rel string) (string, error) {
	// Resolve destDir to an absolute, cleaned path first. Without this a destDir
	// like "." or "out/" (serve's default --dir and receive's default destdir
	// are both ".") never prefix-matches the joined result, rejecting every file.
	base, err := filepath.Abs(destDir)
	if err != nil {
		return "", err
	}
	clean := filepath.Clean("/" + filepath.FromSlash(rel))
	joined := filepath.Join(base, clean)
	if joined != base && !strings.HasPrefix(joined, base+string(filepath.Separator)) {
		return "", fmt.Errorf("unsafe path in manifest: %q", rel)
	}
	return joined, nil
}

// createDestRoot makes sure destDir exists as a directory (see
// RecvOpts.CreateDestDir). os.MkdirAll leaves an existing directory, or a
// symlink the user pointed at one, as it is, and refuses a regular file or a
// dangling symlink in destDir's place without creating what the link names.
// Everything below destDir is still created by mkdirAllWithin, whose
// containment check needs destDir to exist.
func createDestRoot(destDir string) error {
	abs, err := filepath.Abs(destDir)
	if err != nil {
		return fmt.Errorf("create destination directory: %w", err)
	}
	if err := os.MkdirAll(abs, 0o755); err != nil {
		return fmt.Errorf("create destination directory: %w", err)
	}
	return nil
}

// mkdirAllWithin creates dir like os.MkdirAll, but first verifies the deepest
// already-existing ancestor of dir resolves (symlinks and all) within destDir,
// so MkdirAll can't follow a pre-planted symlinked parent to create directories
// outside destDir. A symlink must already exist to be followed, and
// EvalSymlinks resolves the whole chain; components created below the ancestor
// are fresh real dirs.
func mkdirAllWithin(destDir, dir string) error {
	anc := dir
	for {
		if _, err := os.Lstat(anc); err == nil {
			break // deepest existing ancestor
		}
		parent := filepath.Dir(anc)
		if parent == anc {
			break // reached the filesystem root
		}
		anc = parent
	}
	if err := ensureWithin(destDir, anc); err != nil {
		return err
	}
	return os.MkdirAll(dir, 0o755)
}

// ensureWithin verifies that dir, after resolving any symlinks, is still inside
// destDir (also symlink-resolved). Both must exist. This catches a symlinked
// directory pre-planted under destDir that a purely lexical check would miss.
func ensureWithin(destDir, dir string) error {
	absBase, err := filepath.Abs(destDir)
	if err != nil {
		return err
	}
	realBase, err := filepath.EvalSymlinks(absBase)
	if err != nil {
		return err
	}
	realDir, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return err
	}
	if realDir != realBase && !strings.HasPrefix(realDir, realBase+string(filepath.Separator)) {
		return fmt.Errorf("refusing write outside destDir via symlinked directory: %q", dir)
	}
	return nil
}
