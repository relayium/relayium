package account

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"github.com/relayium/relayium/httpx"
	"net/http"
	"strconv"
	"strings"
)

// Form labels and scheduling are public to invited guests. Answers and
// filenames stay inside the authenticated, encrypted manifest.
type collectionForm struct {
	Start      int64    `json:"start,omitempty"`
	Fields     []string `json:"fields,omitempty"`
	Extensions []string `json:"extensions,omitempty"`
	Thanks     string   `json:"thanks,omitempty"`
}

func (v collectionForm) valid(end int64) bool {
	if v.Start < 0 || v.Start >= end || len(v.Fields) > 5 || len(v.Extensions) > 20 || !validCollectionText(v.Thanks, 300) {
		return false
	}
	seen := map[string]bool{}
	for _, label := range v.Fields {
		if !validCollectionText(label, 32) || strings.TrimSpace(label) == "" || strings.Contains(label, "\n") || seen[label] {
			return false
		}
		seen[label] = true
	}
	for _, ext := range v.Extensions {
		if len(ext) < 1 || len(ext) > 12 || strings.Trim(ext, "0123456789abcdefghijklmnopqrstuvwxyz") != "" {
			return false
		}
	}
	return true
}
func writeCollectForm(ctx context.Context, tx *sql.Tx, id string, v *collectionForm) error {
	if v == nil {
		return nil
	}
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO collection_forms(link,settings) VALUES(?,?) ON CONFLICT(link) DO UPDATE SET settings=excluded.settings`, id, string(raw))
	return err
}
func readCollectForm(ctx context.Context, db *sql.DB, id string) (v collectionForm, err error) {
	var raw string
	err = db.QueryRowContext(ctx, "SELECT settings FROM collection_forms WHERE link=?", id).Scan(&raw)
	if err == sql.ErrNoRows {
		return v, nil
	}
	if err == nil {
		err = json.Unmarshal([]byte(raw), &v)
	}
	return
}

// The private collection route is the only route accepting closed ranges.
// Public/limited consumption rules remain unchanged.
func collectionSlice(r *http.Request, sf StoredFile) (int64, int64, bool) {
	if sf.Purpose != collectionPurpose || sf.MaxDownloads != 0 || sf.BurnAfterRead || len(r.Header.Values("Range")) != 1 {
		return 0, 0, false
	}
	val, ok := strings.CutPrefix(r.Header.Get("Range"), "bytes=")
	a, b, cut := strings.Cut(val, "-")
	if !ok || !cut || strings.Trim(a+b, "0123456789") != "" {
		return 0, 0, false
	}
	lo, e := strconv.ParseInt(a, 10, 64)
	hi, f := strconv.ParseInt(b, 10, 64)
	return lo, hi, e == nil && f == nil && lo >= 0 && lo <= hi && hi < sf.Size
}

func (s *Service) collectionManifests(w http.ResponseWriter, r *http.Request, u User) {
	var in struct{ IDs []string }
	r.Body = http.MaxBytesReader(w, r.Body, 2048)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil || len(in.IDs) == 0 || len(in.IDs) > 16 {
		collectFail(w, 400)
		return
	}
	result := make(map[string]any)
	for _, id := range in.IDs {
		if !validCollectHex(id, 32) {
			collectFail(w, 400)
			return
		}
		if _, seen := result[id]; seen {
			continue
		}
		// Reuse the same purpose, owner, quota and expiry checks as GET /meta.
		sf, ok := s.liveFile(r, id)
		if ok {
			result[id] = map[string]any{"encManifest": sf.EncManifest, "size": sf.Size, "slices": sf.MaxDownloads == 0 && !sf.BurnAfterRead}
		}
	}
	httpx.WriteJSON(w, 200, result)
}

func collectionOverview(ctx context.Context, db collectReader, owner string, now int64, links []collectLink, total *int) (map[string]int, error) {
	where, args := (collectionPage{}).filterFrom(owner, now, " FROM collection_entries e LEFT JOIN collection_marks m ON m.upload=e.upload_id")
	var pending, soon int
	// Reuse the live-set walk for the dashboard count. A LEFT JOIN on the
	// unique upload mark avoids looking up the same mark for each aggregate.
	pendingSQL := "coalesce(m.status,'unread') IN ('unread','read')"
	err := db.QueryRowContext(ctx, `SELECT count(*),count(*) FILTER (WHERE `+pendingSQL+`),
        count(*) FILTER (WHERE file_expires<=? AND `+pendingSQL+`)`+where, append([]any{now + 3600}, args...)...).Scan(total, &pending, &soon)
	if err != nil {
		return nil, err
	}
	rows, err := db.QueryContext(ctx, `SELECT c.id,coalesce(f.settings,''),(SELECT count(*) FROM collection_denials d WHERE d.link=c.id AND d.at>?)
 FROM collections c LEFT JOIN collection_forms f ON c.id=f.link WHERE c.owner=?`, now-3600, owner)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	byID := map[string]*collectLink{}
	for i := range links {
		byID[links[i].ID] = &links[i]
	}
	for rows.Next() {
		var id, raw string
		var recent int64
		if err = rows.Scan(&id, &raw, &recent); err != nil {
			return nil, err
		}
		if l := byID[id]; l != nil {
			l.Controls.Recent = recent
			if raw != "" {
				if err = json.Unmarshal([]byte(raw), &l.Form); err != nil {
					return nil, err
				}
			}
		}
	}
	return map[string]int{"pending": pending, "soon": soon}, rows.Err()
}

func findCollectionReference(ctx context.Context, db collectReader, owner string, ref string, now int64) (string, error) {
	// Old entries predate the index. Include unindexed live IDs when checking
	// for ambiguity. A receipt alone never authorizes a download.
	rows, err := db.QueryContext(ctx, `SELECT e.file_id FROM collection_entries e JOIN collections c ON c.id=e.link
 LEFT JOIN collection_references i ON i.upload=e.upload_id
 JOIN stored_files s ON s.id=e.file_id AND s.user_id=c.owner
 WHERE c.owner=? AND c.id NOT IN (SELECT link FROM collection_retired) AND s.purpose=? AND s.expires_at>? AND e.file_expires>? AND e.committed>0 AND (i.ref=? OR i.ref IS NULL)`, owner, collectionPurpose, now, now, ref)
	if err != nil {
		return "", err
	}
	defer rows.Close()
	found := ""
	for rows.Next() {
		var id string
		if err = rows.Scan(&id); err != nil {
			return "", err
		}
		if collectionReference(id) == ref {
			if found != "" {
				return "", fmt.Errorf("ambiguous receipt")
			}
			found = id
		}
	}
	return found, rows.Err()
}

// Incremental migration of immutable historical receipts. New commits write
// their own index entry. Keep legacy lookup working during a rolling update.
func backfillReferences(ctx context.Context, db *sql.DB) error {
	var cursor string
	var done bool
	if err := db.QueryRowContext(ctx, "SELECT cursor,done FROM collection_ref_migration WHERE id=1").Scan(&cursor, &done); err != nil || done {
		return err
	}
	const batch = 128
	rows, err := db.QueryContext(ctx, `SELECT upload_id,file_id FROM collection_entries
      WHERE upload_id>? ORDER BY upload_id LIMIT ?`, cursor, batch)
	if err != nil {
		return err
	}
	defer rows.Close()
	type entry struct{ upload, file string }
	var entries []entry
	for rows.Next() {
		var e entry
		if err := rows.Scan(&e.upload, &e.file); err != nil {
			return err
		}
		entries = append(entries, e)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	last := cursor
	for _, e := range entries {
		last = e.upload
		if e.file == "" {
			continue
		}
		if _, err = tx.ExecContext(ctx, `INSERT OR IGNORE INTO collection_references(upload,ref)
        SELECT upload_id,? FROM collection_entries WHERE upload_id=? AND file_id=? AND committed>0`, collectionReference(e.file), e.upload, e.file); err != nil {
			return err
		}
	}
	if _, err = tx.ExecContext(ctx, "UPDATE collection_ref_migration SET cursor=?,done=? WHERE id=1 AND cursor=?", last, len(entries) < batch, cursor); err != nil {
		return err
	}
	return tx.Commit()
}
