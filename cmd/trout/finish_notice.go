package main

import (
	"fmt"
	"strings"
	"time"

	"task-agent/internal/smelt"
)

// Finish notices are the opt-in half of delegation: a task created (or
// redirected) with notify_on_finish gets one short spoken line from the
// conductor when it ends. Everything else stays silent.

const (
	finishDone     = "done"
	finishFailed   = "failed"
	finishApproval = "approval"
)

func doneFinishMessage(title string) string {
	return fmt.Sprintf("Done: %s.", strings.TrimSpace(title))
}

func failedFinishMessage(title, reason string) string {
	title = strings.TrimSpace(title)
	reason = strings.Join(strings.Fields(reason), " ")
	if reason == "" {
		return fmt.Sprintf("I couldn't finish %s.", title)
	}
	return fmt.Sprintf("I couldn't finish %s: %s", title, truncate(reason, 160))
}

func approvalFinishMessage(title string) string {
	return fmt.Sprintf("%s has changes waiting for approval.", strings.TrimSpace(title))
}

// queueTaskFinishNotice records a notice only if the task still has the
// one-shot flag armed. A task often reaches a terminal state by more than one
// path (error return, deferred cleanup), and this keeps the conductor quiet
// after the first announcement.
func queueTaskFinishNotice(store *Store, taskID, kind, reason string) {
	if store == nil {
		store = &Store{}
	}
	fresh, err := loadStore()
	if err != nil {
		return
	}
	task := fresh.findTask(taskID)
	if task == nil {
		task = store.findTask(taskID)
	}
	if task == nil {
		return
	}

	var message string
	switch kind {
	case finishDone:
		message = doneFinishMessage(task.Title)
	case finishApproval:
		message = approvalFinishMessage(task.Title)
	default:
		message = failedFinishMessage(task.Title, reason)
	}
	if notice := store.queueFinishNotice(taskID, kind, message); notice != nil {
		daemonLog("finish notice %s queued for task %s", kind, taskID)
	}
}

// lastFinishedTurn reads the session's completed-turn counter before a
// follow-up is sent, so a watcher does not mistake the previous turn for the
// new one.
func lastFinishedTurn(sessionID string) int {
	info, err := smelt.FindSession(sessionID)
	if err != nil || info.Activity.LastFinishedTurn == nil {
		return 0
	}
	return *info.Activity.LastFinishedTurn
}

// watchCodingTask follows a delegated smelt session until its turn ends and
// then queues the notice. It normally lives in the daemon, which started the
// session, so it knows the work was delegated even while the TUI is closed.
// Sessions that vanish before completing are reported as failures rather than
// leaving the conductor waiting forever.
func watchCodingTask(taskID, sessionID, screen string, baseline int) {
	if strings.TrimSpace(sessionID) == "" {
		return
	}
	start := time.Now()
	seenWork := false
	var missingSince time.Time
	for {
		if time.Since(start) > 6*time.Hour {
			queueTaskFinishNotice(nil, taskID, finishFailed, "the coding agent did not finish in time")
			return
		}
		info, err := smelt.FindSession(sessionID)
		if err == nil {
			missingSince = time.Time{}
			if info.Activity.Turn != nil && *info.Activity.Turn > 0 {
				seenWork = true
			}
			if info.Activity.Queued > 0 {
				seenWork = true
			}
			if info.State == "busy" || info.Activity.Queued > 0 {
				time.Sleep(3 * time.Second)
				continue
			}
			finished := info.Activity.LastFinishedTurn != nil && *info.Activity.LastFinishedTurn > baseline
			if finished || seenWork {
				reason := strings.ToLower(info.Reason)
				switch {
				case strings.Contains(reason, "approv") || strings.Contains(reason, "permission") || strings.Contains(reason, "confirm"):
					queueTaskFinishNotice(nil, taskID, finishApproval, "")
				case strings.Contains(reason, "fail") || strings.Contains(reason, "error"):
					queueTaskFinishNotice(nil, taskID, finishFailed, info.Reason)
				default:
					queueTaskFinishNotice(nil, taskID, finishDone, "")
				}
				return
			}
			if time.Since(start) > 5*time.Minute {
				// The session is alive but never began the delegated turn. Do not
				// leave the user waiting all night for a notice that cannot come.
				queueTaskFinishNotice(nil, taskID, finishFailed, "the coding agent did not start the task")
				return
			}
			// The session is live but the new turn has not started yet.
			time.Sleep(2 * time.Second)
			continue
		}
		if screen != "" && smelt.ScreenExists(screen) {
			time.Sleep(3 * time.Second)
			continue
		}
		if missingSince.IsZero() {
			missingSince = time.Now()
		}
		if time.Since(missingSince) > 15*time.Second {
			reason := "the coding agent stopped before it finished"
			if !seenWork {
				reason = "the coding agent exited before it started"
			}
			queueTaskFinishNotice(nil, taskID, finishFailed, reason)
			return
		}
		time.Sleep(3 * time.Second)
	}
}
