package main

import (
	"fmt"
	"sync"
)

func needsAgentResponse(t *Task) bool {
	if t.Status == StatusDone {
		return false
	}
	if len(t.Comments) == 0 {
		return true
	}
	return t.Comments[len(t.Comments)-1].Author == "user"
}

var (
	inFlightMu  sync.Mutex
	inFlightIDs = map[string]bool{}
)

// tryClaimTask marks a task as being processed and reports whether the
// caller won the claim. The daemon reloads the store from disk on every
// tick, so without this a task whose agent run outlives one tick interval
// (very likely for the 5s "instant" mode) gets picked up again on the next
// tick before the first run has saved its result — spawning duplicate,
// concurrent LLM calls for the same task and burning through rate limits.
func tryClaimTask(id string) bool {
	inFlightMu.Lock()
	defer inFlightMu.Unlock()
	if inFlightIDs[id] {
		return false
	}
	inFlightIDs[id] = true
	return true
}

// releaseTask must be called (via defer) once a claimed task's agent run finishes.
func releaseTask(id string) {
	inFlightMu.Lock()
	defer inFlightMu.Unlock()
	delete(inFlightIDs, id)
}

func processTask(cfg *Config, task *Task, store *Store) {
	if isAutomatedEmailTask(task) {
		// Automated mail should not consume an agent response. Mark it done
		// silently so it stops looking actionable without posting a comment.
		store.markDone(task.ID)
		return
	}

	// Approving or rejecting the previous run is what publishes changes; don't
	// silently stack a second unreviewed sandbox on top of it.
	if pending := store.pendingChanges(task.ID); pending != nil {
		store.addComment(task.ID, "agent",
			"*Waiting for you to approve or reject the pending changes before the next run.*",
			nil, nil)
		queueTaskFinishNotice(store, task.ID, finishApproval, "")
		return
	}

	// Classify newly created tasks (and old tasks with no category) before
	// deciding whether this is an email, calendar, coding, or general task.
	// A failed classification blocks the run: no tool may execute until the
	// request has a resolved category.
	if effectiveCategory(task) == CategoryPending {
		result, err := classifyTask(configForTask(cfg, task), task)
		if err != nil {
			daemonLog("classify task %s: %v", task.ID, err)
			store.addComment(task.ID, "agent",
				fmt.Sprintf("*Could not classify this request, so no tools were run. Reply to retry classification.*\n\n`%s`", err),
				nil, nil)
			queueTaskFinishNotice(store, task.ID, finishFailed, "could not classify the request")
			return
		}
		if fresh := store.setCategory(task.ID, result.Category, result.Path, result.URL); fresh != nil {
			task = fresh
		} else {
			task.Category = result.Category
			task.ProjectPath = result.Path
			task.ProjectURL = result.URL
		}
	}
	if effectiveCategory(task) == CategoryPending {
		store.addComment(task.ID, "agent",
			"*This task still has no category; no tools were run. Reply to retry classification.*",
			nil, nil)
		queueTaskFinishNotice(store, task.ID, finishFailed, "the task still has no category")
		return
	}

	// The tab the task was created in (or the built-in tab for its category)
	// selects the tool subset and the model override for this run.
	tab := cfg.tabForTask(task)
	runCfg := configForTab(cfg, tab)

	if effectiveCategory(task) == CategoryCoding {
		if task.SmeltScreen != "" && screenSessionExists(task.SmeltScreen) {
			store.addComment(task.ID, "agent",
				fmt.Sprintf("*This coding task is already running in smelt (`%s`). Press enter on the Coding tab to attach and steer it.*", task.SmeltScreen),
				nil, nil)
			return
		}
		delegateCodingTask(cfg, task, store)
		if task.NotifyOnFinish {
			if fresh := store.findTask(task.ID); fresh != nil && fresh.SmeltSessionID != "" {
				go watchCodingTask(task.ID, fresh.SmeltSessionID, fresh.SmeltScreen, 0)
			}
		}
		return
	}

	workspace := cfg.WorkDir
	if workspace == "" {
		workspace = defaultWorkspace()
	}

	sandbox, err := newSandbox(task.ID, workspace)
	if err != nil {
		store.addComment(task.ID, "agent",
			fmt.Sprintf("*Could not set up sandbox: %s*", err), nil, nil)
		queueTaskFinishNotice(store, task.ID, finishFailed, err.Error())
		return
	}
	exec := newSandboxExecutorForTab(sandbox, effectiveCategory(task), &tab)
	exec.cfg = runCfg

	store.setProcessing(task.ID, true)
	defer store.setProcessing(task.ID, false)
	exec.OnToolCall = func(description string) {
		store.setActivity(task.ID, description)
	}

	raw, files, err := callLLMLoop(runCfg, task, exec)
	if err != nil {
		sandbox.Discard()
		store.addComment(task.ID, "agent",
			fmt.Sprintf("*Agent error: %s*", err), nil, nil)
		queueTaskFinishNotice(store, task.ID, finishFailed, err.Error())
		return
	}

	// Strip file links block (already handled by callLLMLoop / parseAgentResponse)
	body, emailDraft := parseEmailDraft(raw)
	applyReplyContext(task, emailDraft)
	if effectiveCategory(task) == CategoryEmail {
		// The draft is the actual message; keep the surrounding note short.
		body = condenseEmailSummary(body)
	}

	// Email tasks always get a draft, even when the main response forgot the
	// block or email mode is summary-only.
	if effectiveCategory(task) == CategoryEmail && emailDraft == nil {
		generated, genErr := generateRequiredEmailDraft(runCfg, task)
		if genErr != nil {
			body += fmt.Sprintf("\n\n*Email task: could not generate the mandatory draft: %s*", genErr)
		} else {
			emailDraft = generated
		}
	}

	// Mode 3: auto-send immediately
	if emailDraft != nil && cfg.EmailMode == EmailModeAutoSend {
		if sendErr := sendEmail(cfg, emailDraft); sendErr != nil {
			body += fmt.Sprintf("\n\n*Email send failed: %s*", sendErr)
			emailDraft.Status = "rejected"
		} else {
			now := nowTime()
			emailDraft.Status = "sent"
			emailDraft.SentAt = &now
		}
	}

	changes, diffErr := sandbox.Diff()
	if diffErr != nil {
		body += fmt.Sprintf("\n\n*Could not diff sandbox: %s*", diffErr)
		sandbox.Discard()
		changes = nil
	} else if changes == nil {
		sandbox.Discard()
	}

	store.addCommentWithChanges(task.ID, "agent", body, files, emailDraft, changes)
	store.markInProgress(task.ID)

	switch {
	case diffErr != nil:
		queueTaskFinishNotice(store, task.ID, finishFailed, "could not collect the sandbox changes")
	case changes != nil:
		queueTaskFinishNotice(store, task.ID, finishApproval, "")
	case emailDraft != nil && emailDraft.Status == "pending":
		queueTaskFinishNotice(store, task.ID, finishApproval, "")
	default:
		queueTaskFinishNotice(store, task.ID, finishDone, "")
	}

	if cfg.NotifyWebhookURL != "" {
		go func() {
			if err := sendWebhookNotification(cfg, task.Title, body); err != nil {
				daemonLog("webhook notification failed: %v", err)
			}
		}()
	}
}
