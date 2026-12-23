package main

import (
	"encoding/json"
	"fmt"
	"os"
	"time"
)

var calendarDigestFile = dataPath("calendar_digest.json")

type calendarDigestState struct {
	Date string `json:"date"`
}

// runCalendarDigestScheduler creates one Calendar-tab overview task per day at
// 8am local time (or as soon as the daemon starts after 8am).
func runCalendarDigestScheduler() {
	maybeStartCalendarDigest()
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	for range ticker.C {
		maybeStartCalendarDigest()
	}
}

func maybeStartCalendarDigest() {
	now := time.Now()
	if now.Hour() < 8 {
		return
	}
	today := now.Format("2006-01-02")

	var state calendarDigestState
	if data, err := os.ReadFile(calendarDigestFile); err == nil {
		_ = json.Unmarshal(data, &state)
	}
	if state.Date == today {
		return
	}

	cfg, err := loadConfig()
	if err != nil || cfg == nil {
		return
	}
	store, err := loadStore()
	if err != nil || store == nil {
		return
	}

	title := fmt.Sprintf("Daily calendar overview — %s", now.Format("Mon Jan 2"))
	description := "Give me a concise overview of my calendar: today, tomorrow, and anything important in the next 7 days. Call list_calendar_events first. Include times, titles, locations, and any conflicts or back-to-back stretches."
	task := store.addTaskWithCategory(title, description, CategoryCalendar, nil)

	// Record the day before dispatching so a slow run can't create duplicates.
	data, _ := json.Marshal(calendarDigestState{Date: today})
	_ = atomicWriteFile(calendarDigestFile, data, 0644)

	if task != nil && tryClaimTask(task.ID) {
		go func() {
			defer releaseTask(task.ID)
			processTask(cfg, task, store)
		}()
	}
}
