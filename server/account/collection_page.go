package account

import (
	"context"
	"net/url"
	"strconv"
	"strings"
)

const collectMark = "coalesce((SELECT m.status FROM collection_marks m WHERE m.upload=e.upload_id),'unread')"

type collectionPage struct {
	Status              string
	Limit               int
	Order, Link, Cursor string
	From, Until         int64
}

func parseCollectionPage(q url.Values) (p collectionPage, ok bool) {
	p.Status = q.Get("status")
	switch p.Status {
	case "", "pending", "soon", "unread", "read", "saved", "done":
	default:
		return
	}
	p.Order, p.Link, p.Cursor = q.Get("order"), q.Get("link"), q.Get("cursor")
	if p.Order != "" && p.Order != "recent" && p.Order != "expiry" || p.Link != "" && !validCollectHex(p.Link, 32) {
		return
	}
	if q.Has("limit") {
		n, err := strconv.Atoi(q.Get("limit"))
		if err != nil || n < 1 || n > 100 {
			return
		}
		p.Limit = n
	}
	for k, v := range map[string]*int64{"from": &p.From, "until": &p.Until} {
		if q.Has(k) {
			n, err := strconv.ParseInt(q.Get(k), 10, 64)
			if err != nil || n <= 0 || n > collectForever {
				return
			}
			*v = n
		}
	}
	if p.Cursor != "" {
		if p.Limit == 0 {
			return
		}
		part, id, _ := strings.Cut(p.Cursor, ".")
		t, err := strconv.ParseInt(part, 10, 64)
		if err != nil || t <= 0 || !validCollectHex(id, 32) {
			return
		}
	}
	return p, true
}
func (p collectionPage) filter(owner string, now int64) (string, []any) {
	return p.filterFrom(owner, now, " FROM collection_entries e")
}
func (p collectionPage) filterFrom(owner string, now int64, from string) (string, []any) {
	where := from + ` WHERE committed>0 AND file_expires>?
 AND link IN (SELECT id FROM collections WHERE owner=? AND id NOT IN (SELECT link FROM collection_retired)) AND EXISTS (
 SELECT 1 FROM stored_files f WHERE f.id=e.file_id AND f.user_id=? AND f.purpose=? AND f.expires_at>?)`
	args := []any{now, owner, owner, collectionPurpose, now}
	if p.Status == "pending" || p.Status == "soon" {
		where += " AND " + collectMark + " IN ('unread','read')"
		if p.Status == "soon" {
			where += " AND file_expires<=?"
			args = append(args, now+3600)
		}
	} else if p.Status != "" {
		where += " AND " + collectMark + "=?"
		args = append(args, p.Status)
	}
	if p.Link != "" {
		where += " AND link=?"
		args = append(args, p.Link)
	}
	if p.From > 0 {
		where += " AND committed>=?"
		args = append(args, p.From)
	}
	if p.Until > 0 {
		where += " AND committed<?"
		args = append(args, p.Until)
	}
	return where, args
}
func (p collectionPage) list(ctx context.Context, db collectReader, where string, args []any) ([]collectEntry, string, error) {
	field, op, order := "committed", "<", " DESC"
	if p.Order == "expiry" {
		field, op, order = "file_expires", ">", " ASC"
	}
	if p.Cursor != "" {
		part, id, _ := strings.Cut(p.Cursor, ".")
		t, _ := strconv.ParseInt(part, 10, 64)
		where += " AND (" + field + ",file_id)" + op + "(?,?)"
		args = append(args, t, id)
	}
	where += " ORDER BY " + field + order + ",file_id" + order
	if p.Limit > 0 {
		where += " LIMIT ?"
		args = append(args, p.Limit+1)
	}
	rows, err := db.QueryContext(ctx, "SELECT "+collectEntryFields+","+collectMark+where, args...)
	if err != nil {
		return nil, "", err
	}
	defer rows.Close()
	items := []collectEntry{}
	for rows.Next() {
		e, err := scanCollectionEntry(rows, true)
		if err != nil {
			return nil, "", err
		}
		if p.Limit > 0 && len(items) == p.Limit {
			last := items[p.Limit-1]
			n := last.Committed
			if p.Order == "expiry" {
				n = last.FileExpires
			}
			return items, strconv.FormatInt(n, 10) + "." + last.FileID, nil
		}
		items = append(items, e)
	}
	return items, "", rows.Err()
}

// Read only the IDs of addresses with copies. Encrypted records are
// fetched separately and only by a connected browser missing that key.
func collectionCopied(ctx context.Context, db collectReader, owner, gen string, links []collectLink) (int, error) {
	rows, err := db.QueryContext(ctx, `SELECT b.link FROM collection_copies b JOIN collections c ON c.id=b.link JOIN collection_profiles p ON c.owner=p.owner WHERE c.owner=? AND p.sync_id=? AND c.id NOT IN (SELECT link FROM collection_retired)`, owner, gen)
	if err != nil {
		return 0, err
	}
	defer rows.Close()
	ids := make(map[string]bool)
	for rows.Next() {
		var id string
		if err = rows.Scan(&id); err != nil {
			return 0, err
		}
		ids[id] = true
	}
	for i := range links {
		links[i].Copied = ids[links[i].ID]
	}
	return len(ids), rows.Err()
}
