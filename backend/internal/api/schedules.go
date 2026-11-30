package api

import (
	"net/http"
	"time"

	"github.com/google/uuid"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/materializer"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// registerSchedules wires both halves of issue #7's Schedule/Playout split:
// Schedule itself (a reusable, named group of rules — assigning one to a
// channel is PUT /channels/{id}'s job, see channels.go) and ScheduleItem (one
// recurrence rule inside it, schedule_entry's old shape minus channel_id).
func registerSchedules(mux Router, db storage.DB, mat *materializer.Materializer) {
	mux.HandleFunc("POST /schedules", createSchedule(db))
	mux.HandleFunc("GET /schedules", listSchedules(db))
	mux.HandleFunc("GET /schedules/{id}", getSchedule(db))
	mux.HandleFunc("PUT /schedules/{id}", updateSchedule(db))
	mux.HandleFunc("DELETE /schedules/{id}", deleteSchedule(db, mat))

	mux.HandleFunc("POST /schedules/{id}/items", createScheduleItem(db, mat))
	mux.HandleFunc("GET /schedules/{id}/items", listScheduleItems(db))
	mux.HandleFunc("GET /schedule-items/{id}", getScheduleItem(db))
	mux.HandleFunc("PUT /schedule-items/{id}", updateScheduleItem(db, mat))
	mux.HandleFunc("DELETE /schedule-items/{id}", deleteScheduleItem(db, mat))
}

const scheduleColumns = "id, tenant_id, name, description, created_at, updated_at"

// scheduleItemColumns aliases recurrence_type to Recurrence, the struct field
// name domain.ScheduleItem actually has — same pattern as fillerRuleColumns
// in filler.go. collection_name is a correlated subquery, like blockColumns':
// an item that airs a collection as the rule it is (issue #100) has no block to
// join through, and without it the UI could only print the raw collection id.
const scheduleItemColumns = "id, tenant_id, schedule_id, COALESCE(block_id, '') AS block_id, COALESCE(collection_id, '') AS collection_id, (SELECT c.name FROM collection c WHERE c.tenant_id = schedule_item.tenant_id AND c.id = schedule_item.collection_id) AS collection_name, COALESCE(playback_order, '') AS playback_order, recurrence_type AS recurrence, days_of_week, start_time_local, start_at, duration_minutes, active, created_at, updated_at"

type scheduleRequest struct {
	Name        string  `json:"name"`
	Description *string `json:"description"`
}

func fetchSchedule(db storage.DB, r *http.Request, id string) (domain.Schedule, error) {
	var s domain.Schedule
	err := db.Query(r.Context(), &s,
		"SELECT "+scheduleColumns+" FROM schedule WHERE tenant_id = ? AND id = ?",
		DefaultTenantID, id,
	)
	return s, err
}

func createSchedule(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req scheduleRequest
		if err := decodeJSON(r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if req.Name == "" {
			writeError(w, http.StatusBadRequest, "name is required")
			return
		}
		now := time.Now().UnixMilli()
		s := domain.Schedule{
			ID:          uuid.NewString(),
			TenantID:    DefaultTenantID,
			Name:        req.Name,
			Description: req.Description,
			CreatedAt:   now,
			UpdatedAt:   now,
		}
		err := db.Exec(r.Context(),
			"INSERT INTO schedule (id, tenant_id, name, description, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
			s.ID, s.TenantID, s.Name, s.Description, s.CreatedAt, s.UpdatedAt,
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusCreated, s)
	}
}

func listSchedules(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var schedules []domain.Schedule
		err := db.Query(r.Context(), &schedules,
			"SELECT "+scheduleColumns+" FROM schedule WHERE tenant_id = ? ORDER BY name",
			DefaultTenantID,
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, schedules)
	}
}

func getSchedule(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		s, err := fetchSchedule(db, r, r.PathValue("id"))
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, s)
	}
}

func updateSchedule(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		if _, err := fetchSchedule(db, r, id); err != nil {
			handleDBError(w, err)
			return
		}
		var req scheduleRequest
		if err := decodeJSON(r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if req.Name == "" {
			writeError(w, http.StatusBadRequest, "name is required")
			return
		}
		// A Schedule's own name/description never affects EPG materialization
		// (only its items and who it's assigned to do), so this never calls
		// mat.Trigger().
		err := db.Exec(r.Context(),
			"UPDATE schedule SET name = ?, description = ?, updated_at = ? WHERE tenant_id = ? AND id = ?",
			req.Name, req.Description, time.Now().UnixMilli(), DefaultTenantID, id,
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		s, err := fetchSchedule(db, r, id)
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, s)
	}
}

func deleteSchedule(db storage.DB, mat *materializer.Materializer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		if _, err := fetchSchedule(db, r, id); err != nil {
			handleDBError(w, err)
			return
		}
		// ON DELETE CASCADE drops this Schedule's schedule_item rows;
		// channel.schedule_id referencing it is NOT ON DELETE SET NULL (SQLite
		// requires that to be spelled out at creation time, which the initial
		// migration didn't need), so a channel still pointing at it would
		// violate the FK — surfaced as a normal handleDBError, same as any
		// other in-use-reference delete in this codebase.
		var users []string
		if err := db.Query(r.Context(), &users, "SELECT id FROM channel WHERE tenant_id = ? AND (schedule_id = ? OR base_schedule_id = ?)", DefaultTenantID, id, id); err != nil {
			handleDBError(w, err)
			return
		}
		if len(users) == 0 {
			// Materialized rows reference their source item (no ON DELETE
			// action); detach them so the cascade can proceed. Only done
			// when the delete will go through, so a refused delete never
			// loses the linkage.
			if err := db.Exec(r.Context(),
				"UPDATE epg_entry SET source_schedule_item_id = NULL WHERE source_schedule_item_id IN (SELECT id FROM schedule_item WHERE schedule_id = ?)", id,
			); err != nil {
				handleDBError(w, err)
				return
			}
		}
		if err := db.Exec(r.Context(), "DELETE FROM schedule WHERE tenant_id = ? AND id = ?", DefaultTenantID, id); err != nil {
			handleDBError(w, err)
			return
		}
		mat.ResetAfterScheduleEdit(r.Context(), DefaultTenantID, id)
		w.WriteHeader(http.StatusNoContent)
	}
}

// scheduleItemRequest is one recurrence rule. Exactly one target: block_id (an
// authored list) or collection_id (a rule aired as it is, with playback_order).
type scheduleItemRequest struct {
	BlockID        string  `json:"block_id"`
	CollectionID   string  `json:"collection_id"`
	PlaybackOrder  string  `json:"playback_order"`
	RecurrenceType string  `json:"recurrence_type"`
	DaysOfWeek     []int   `json:"days_of_week"`
	StartTimeLocal *string `json:"start_time_local"`
	StartAt        *int64  `json:"start_at"`
	// DurationMinutes is the length of the window this occurrence claims
	// (issue #120); nil means "until the next occurrence".
	DurationMinutes *int  `json:"duration_minutes"`
	Active          *bool `json:"active"`
}

// requestWeekdays is the item's stored weekday set: the validated, sorted
// list for a weekly item, empty for any other recurrence.
func requestWeekdays(req scheduleItemRequest) domain.Weekdays {
	if req.RecurrenceType != string(domain.RecurrenceWeekly) {
		return domain.Weekdays{}
	}
	days, _ := domain.NormalizeWeekdays(req.DaysOfWeek) // validated by the caller
	return days
}

func validateScheduleItemRequest(req scheduleItemRequest) (string, bool) {
	switch {
	case req.BlockID == "" && req.CollectionID == "":
		return "one of block_id or collection_id is required", false
	case req.BlockID != "" && req.CollectionID != "":
		return "block_id and collection_id are mutually exclusive", false
	case req.CollectionID != "" && req.PlaybackOrder == "":
		return "playback_order is required for a collection item", false
	case req.CollectionID == "" && req.PlaybackOrder != "":
		return "playback_order is only valid for a collection item", false
	case req.PlaybackOrder != "" && !domain.ValidCriteriaOrder(req.PlaybackOrder):
		return "playback_order must be one of title, release_date, random, shuffle, interleaved", false
	}
	switch domain.RecurrenceType(req.RecurrenceType) {
	case domain.RecurrenceWeekly:
		if _, err := domain.NormalizeWeekdays(req.DaysOfWeek); err != nil {
			return err.Error(), false
		}
		if req.StartTimeLocal == nil {
			return "start_time_local is required for weekly recurrence", false
		}
		if _, err := time.Parse("15:04", *req.StartTimeLocal); err != nil {
			return "start_time_local must be HH:MM", false
		}
	case domain.RecurrenceOnce:
		if req.StartAt == nil {
			return "start_at is required for once recurrence", false
		}
		if len(req.DaysOfWeek) > 0 {
			return "days_of_week is only valid for weekly recurrence", false
		}
	case domain.RecurrenceContinuous:
		if len(req.DaysOfWeek) > 0 {
			return "days_of_week is only valid for weekly recurrence", false
		}
		if req.DurationMinutes != nil {
			return "duration_minutes is not valid for continuous recurrence", false
		}
		// No time fields: the item fills whatever the timed items leave.
		// "At most one per schedule" is checked against the DB by the handlers.
	default:
		return "recurrence_type must be one of weekly, once, continuous", false
	}
	if req.DurationMinutes != nil && (*req.DurationMinutes < 1 || *req.DurationMinutes > 1440) {
		return "duration_minutes must be between 1 and 1440", false
	}
	return "", true
}

// errSecondContinuous is the message for the one-continuous-item-per-schedule
// rule (see checkSingleContinuous).
const errSecondContinuous = "a schedule can have at most one continuous item"

// checkSingleContinuous reports whether adding (or changing the item with id
// excludeID into) a continuous item would leave the schedule with exactly one.
// Inactive items count too, so re-activating one can never break the rule.
func checkSingleContinuous(db storage.DB, r *http.Request, scheduleID, excludeID string) (bool, error) {
	var ids []string
	err := db.Query(r.Context(), &ids,
		"SELECT id FROM schedule_item WHERE tenant_id = ? AND schedule_id = ? AND recurrence_type = 'continuous' AND id != ?",
		DefaultTenantID, scheduleID, excludeID,
	)
	return len(ids) == 0, err
}

func fetchScheduleItem(db storage.DB, r *http.Request, id string) (domain.ScheduleItem, error) {
	var si domain.ScheduleItem
	err := db.Query(r.Context(), &si,
		"SELECT "+scheduleItemColumns+" FROM schedule_item WHERE tenant_id = ? AND id = ?",
		DefaultTenantID, id,
	)
	return si, err
}

func createScheduleItem(db storage.DB, mat *materializer.Materializer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		scheduleID := r.PathValue("id")
		if _, err := fetchSchedule(db, r, scheduleID); err != nil {
			handleDBError(w, err)
			return
		}
		var req scheduleItemRequest
		if err := decodeJSON(r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if msg, ok := validateScheduleItemRequest(req); !ok {
			writeError(w, http.StatusBadRequest, msg)
			return
		}
		if _, err := collectionRef(r.Context(), db, &req.CollectionID); err != nil {
			writeCollectionRefError(w, err)
			return
		}
		if req.RecurrenceType == string(domain.RecurrenceContinuous) {
			ok, err := checkSingleContinuous(db, r, scheduleID, "")
			if err != nil {
				handleDBError(w, err)
				return
			}
			if !ok {
				writeError(w, http.StatusConflict, errSecondContinuous)
				return
			}
			req.StartTimeLocal, req.StartAt, req.DurationMinutes = nil, nil, nil
		}
		active := true
		if req.Active != nil {
			active = *req.Active
		}
		now := time.Now().UnixMilli()
		si := domain.ScheduleItem{
			ID:              uuid.NewString(),
			TenantID:        DefaultTenantID,
			ScheduleID:      scheduleID,
			BlockID:         req.BlockID,
			CollectionID:    req.CollectionID,
			PlaybackOrder:   req.PlaybackOrder,
			Recurrence:      domain.RecurrenceType(req.RecurrenceType),
			DaysOfWeek:      requestWeekdays(req),
			StartTimeLocal:  req.StartTimeLocal,
			StartAt:         req.StartAt,
			DurationMinutes: req.DurationMinutes,
			Active:          active,
			CreatedAt:       now,
			UpdatedAt:       now,
		}
		err := db.Exec(r.Context(),
			`INSERT INTO schedule_item (id, tenant_id, schedule_id, block_id, collection_id, playback_order, recurrence_type, days_of_week, start_time_local, start_at, duration_minutes, active, created_at, updated_at)
			 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			si.ID, si.TenantID, si.ScheduleID, nullIfEmpty(si.BlockID), nullIfEmpty(si.CollectionID),
			nullIfEmpty(si.PlaybackOrder), string(si.Recurrence), si.DaysOfWeek, si.StartTimeLocal,
			si.StartAt, si.DurationMinutes, si.Active, si.CreatedAt, si.UpdatedAt,
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		mat.ResetAfterScheduleEdit(r.Context(), DefaultTenantID, scheduleID)
		// Answer with what a GET would: the row it just wrote, collection_name
		// included, so a client never has to re-read to label the item.
		created, err := fetchScheduleItem(db, r, si.ID)
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusCreated, created)
	}
}

func listScheduleItems(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		scheduleID := r.PathValue("id")
		if _, err := fetchSchedule(db, r, scheduleID); err != nil {
			handleDBError(w, err)
			return
		}
		var items []domain.ScheduleItem
		err := db.Query(r.Context(), &items,
			"SELECT "+scheduleItemColumns+" FROM schedule_item WHERE tenant_id = ? AND schedule_id = ? ORDER BY created_at",
			DefaultTenantID, scheduleID,
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, items)
	}
}

func getScheduleItem(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		si, err := fetchScheduleItem(db, r, r.PathValue("id"))
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, si)
	}
}

func updateScheduleItem(db storage.DB, mat *materializer.Materializer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		existing, err := fetchScheduleItem(db, r, id)
		if err != nil {
			handleDBError(w, err)
			return
		}
		var req scheduleItemRequest
		if err := decodeJSON(r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if msg, ok := validateScheduleItemRequest(req); !ok {
			writeError(w, http.StatusBadRequest, msg)
			return
		}
		if _, err := collectionRef(r.Context(), db, &req.CollectionID); err != nil {
			writeCollectionRefError(w, err)
			return
		}
		if req.RecurrenceType == string(domain.RecurrenceContinuous) {
			ok, err := checkSingleContinuous(db, r, existing.ScheduleID, id)
			if err != nil {
				handleDBError(w, err)
				return
			}
			if !ok {
				writeError(w, http.StatusConflict, errSecondContinuous)
				return
			}
			req.StartTimeLocal, req.StartAt, req.DurationMinutes = nil, nil, nil
		}
		active := true
		if req.Active != nil {
			active = *req.Active
		}
		// scheduleID is immutable via PUT (items don't move between schedules).
		err = db.Exec(r.Context(),
			`UPDATE schedule_item SET block_id = ?, collection_id = ?, playback_order = ?, recurrence_type = ?,
			 days_of_week = ?, start_time_local = ?, start_at = ?, duration_minutes = ?, active = ?, updated_at = ? WHERE tenant_id = ? AND id = ?`,
			nullIfEmpty(req.BlockID), nullIfEmpty(req.CollectionID), nullIfEmpty(req.PlaybackOrder),
			req.RecurrenceType, requestWeekdays(req), req.StartTimeLocal, req.StartAt,
			req.DurationMinutes, active, time.Now().UnixMilli(), DefaultTenantID, id,
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		mat.ResetAfterScheduleEdit(r.Context(), DefaultTenantID, existing.ScheduleID)
		si, err := fetchScheduleItem(db, r, id)
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, si)
	}
}

func deleteScheduleItem(db storage.DB, mat *materializer.Materializer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		existing, err := fetchScheduleItem(db, r, id)
		if err != nil {
			handleDBError(w, err)
			return
		}
		// Materialized rows reference their source item (no ON DELETE
		// action); detach them first, the reset below regenerates the grid.
		if err := db.Exec(r.Context(), "UPDATE epg_entry SET source_schedule_item_id = NULL WHERE source_schedule_item_id = ?", id); err != nil {
			handleDBError(w, err)
			return
		}
		if err := db.Exec(r.Context(), "DELETE FROM schedule_item WHERE tenant_id = ? AND id = ?", DefaultTenantID, id); err != nil {
			handleDBError(w, err)
			return
		}
		mat.ResetAfterScheduleEdit(r.Context(), DefaultTenantID, existing.ScheduleID)
		w.WriteHeader(http.StatusNoContent)
	}
}
