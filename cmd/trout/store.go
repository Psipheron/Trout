package main

import (
	"encoding/json"
	"os"
	"syscall"
	"time"
)

var storeFile = dataPath("tasks.json")
var storeLockFile = dataPath("tasks.lock")

type Status string

const (
	StatusTodo       Status = "todo"
	StatusInProgress Status = "in_progress"
	StatusDone       Status = "done"
)

// Category routes a task to a tab and decides how the daemon handles it.
type Category string

const (
	CategoryPending  Category = "pending" // waiting for the classifier
	CategoryEmail    Category = "email"
	CategoryCoding   Category = "coding"
	CategoryCalendar Category = "calendar"
	CategoryOther    Category = "other"
)

func effectiveCategory(t *Task) Category {
	if t.Category == "" {
		return CategoryPending
	}
	return t.Category
}

func categoryLabel(c Category) string {
	switch c {
	case CategoryEmail:
		return "email"
	case CategoryCoding:
		return "coding"
	case CategoryCalendar:
		return "calendar"
	case CategoryPending:
		return "classifying"
	default:
		return "other"
	}
}

type Comment struct {
	ID         string      `json:"id"`
	Author     string      `json:"author"` // "user" or "agent"
	Body       string      `json:"body"`
	Files      []string    `json:"files,omitempty"`
	EmailDraft *EmailDraft `json:"email_draft,omitempty"`
	Changes    *ChangeSet  `json:"changes,omitempty"`
	CreatedAt  time.Time   `json:"created_at"`
}

// EmailMeta records the message a task was created from so replies can be
// threaded onto the original conversation.
type EmailMeta struct {
	From       string `json:"from,omitempty"`
	MessageID  string `json:"message_id,omitempty"`
	References string `json:"references,omitempty"`
	ThreadID   string `json:"thread_id,omitempty"`
}

type Task struct {
	ID              string     `json:"id"`
	Title           string     `json:"title"`
	Description     string     `json:"description"`
	Status          Status     `json:"status"`
	CreatedAt       time.Time  `json:"created_at"`
	Comments        []Comment  `json:"comments"`
	HasUnread       bool       `json:"has_unread"`
	Tags            []string   `json:"tags,omitempty"`
	Processing      bool       `json:"processing,omitempty"`
	CurrentActivity string     `json:"current_activity,omitempty"`
	EmailMeta       *EmailMeta `json:"email_meta,omitempty"`

	// Category/ProjectPath are set once by the classifier (or directly by
	// Gmail polling and the calendar scheduler).
	Category    Category `json:"category,omitempty"`
	ProjectPath string   `json:"project_path,omitempty"`

	// Coding tasks are delegated to a detached smelt session in a screen
	// server. Enter on the Coding tab attaches to it.
	SmeltScreen    string     `json:"smelt_screen,omitempty"`
	SmeltSessionID string     `json:"smelt_session_id,omitempty"`
	SmeltProject   string     `json:"smelt_project,omitempty"`
	SmeltStartedAt *time.Time `json:"smelt_started_at,omitempty"`
}

type Store struct {
	Tasks  []*Task `json:"tasks"`
	nextID int
}

func loadStore() (*Store, error) {
	data, err := os.ReadFile(storeFile)
	if err != nil {
		if os.IsNotExist(err) {
			return &Store{}, nil
		}
		return nil, err
	}
	var s Store
	if err := json.Unmarshal(data, &s); err != nil {
		return nil, err
	}
	return &s, nil
}

func saveStore(s *Store) error {
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	return atomicWriteFile(storeFile, data, 0644)
}

// withStoreLock serializes read-modify-write cycles across processes (the
// TUI and the daemon both read/write tasks.json independently) using an
// OS-level advisory lock, so two writers can never interleave their writes.
func withStoreLock(fn func() error) error {
	f, err := os.OpenFile(storeLockFile, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer f.Close()
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	defer syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
	return fn()
}

// mutateStore loads the freshest copy of the store from disk (under the
// store lock), applies fn to it, saves it, and returns the fresh store.
// Every mutating Store method goes through this instead of saving the
// caller's own (possibly stale) in-memory snapshot, so a long-lived TUI
// session can never clobber writes made by the daemon (or vice versa)
// since the store was last loaded.
func mutateStore(fn func(fresh *Store)) (*Store, error) {
	var fresh *Store
	err := withStoreLock(func() error {
		var err error
		fresh, err = loadStore()
		if err != nil {
			return err
		}
		fn(fresh)
		return saveStore(fresh)
	})
	return fresh, err
}

// findTask returns the task with the given ID from this store's in-memory
// snapshot, or nil. Callers that hold a *Task across a mutating call (e.g.
// the TUI's open task detail view) should re-fetch via this after any
// mutateStore-backed call, since that call replaces s.Tasks with freshly
// loaded (and therefore different) *Task pointers.
func (s *Store) findTask(id string) *Task {
	for _, t := range s.Tasks {
		if t.ID == id {
			return t
		}
	}
	return nil
}

func (s *Store) addTask(title, description string) *Task {
	return s.addTaskWithCategory(title, description, CategoryPending, nil)
}

func (s *Store) addTaskWithCategory(title, description string, category Category, meta *EmailMeta) *Task {
	var t *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		fresh.nextID++
		t = &Task{
			ID:          newID(),
			Title:       title,
			Description: description,
			Status:      StatusTodo,
			CreatedAt:   time.Now(),
			EmailMeta:   meta,
			Category:    category,
		}
		fresh.Tasks = append(fresh.Tasks, t)
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return t
}

// addEmailTask creates a task carrying the Gmail metadata needed to reply in
// the original thread.
func (s *Store) addEmailTask(title, description string, meta *EmailMeta) *Task {
	return s.addTaskWithCategory(title, description, CategoryEmail, meta)
}

func (s *Store) deleteTask(id string) {
	fresh, _ := mutateStore(func(fresh *Store) {
		for i, t := range fresh.Tasks {
			if t.ID == id {
				fresh.Tasks = append(fresh.Tasks[:i], fresh.Tasks[i+1:]...)
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
}

// cycleStatus advances a task todo -> in_progress -> done -> todo and
// returns the task's fresh pointer (or nil if the task no longer exists).
func (s *Store) cycleStatus(id string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				switch t.Status {
				case StatusTodo:
					t.Status = StatusInProgress
				case StatusInProgress:
					t.Status = StatusDone
				case StatusDone:
					t.Status = StatusTodo
				}
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// setTags replaces a task's tags and returns its fresh pointer.
func (s *Store) setTags(id string, tags []string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.Tags = tags
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// setCategory records the classifier result and returns the fresh task.
func (s *Store) setCategory(id string, category Category, projectPath string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.Category = category
				t.ProjectPath = projectPath
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// setSmelt records the detached screen session running a coding task.
func (s *Store) setSmelt(id, screen, sessionID, project string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		now := time.Now()
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.SmeltScreen = screen
				t.SmeltSessionID = sessionID
				t.SmeltProject = project
				t.SmeltStartedAt = &now
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// setProcessing marks whether a task currently has an agent run in flight,
// clearing CurrentActivity whenever it's set back to false.
func (s *Store) setProcessing(id string, on bool) {
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.Processing = on
				if !on {
					t.CurrentActivity = ""
				}
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
}

// setActivity records a short human-readable description of the tool call
// the agent is currently running, for display in the TUI.
func (s *Store) setActivity(id, activity string) {
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.CurrentActivity = activity
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
}

// markRead clears a task's unread flag and returns its fresh pointer.
func (s *Store) markRead(id string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.HasUnread = false
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// markInProgress transitions a task from todo to in_progress (a no-op for
// any other status) and returns its fresh pointer.
func (s *Store) markInProgress(id string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				if t.Status == StatusTodo {
					t.Status = StatusInProgress
				}
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// markDone transitions a task to done and returns its fresh pointer.
func (s *Store) markDone(id string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.Status = StatusDone
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// setStatus sets a task to an exact status and returns its fresh pointer.
func (s *Store) setStatus(id string, status Status) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == id {
				t.Status = status
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

func (s *Store) addComment(taskID, author, body string, files []string, draft *EmailDraft) *Task {
	return s.addCommentWithChanges(taskID, author, body, files, draft, nil)
}

// addCommentWithChanges posts a comment and attaches a sandbox change set for
// review, if the run changed anything.
func (s *Store) addCommentWithChanges(taskID, author, body string, files []string, draft *EmailDraft, changes *ChangeSet) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		for _, t := range fresh.Tasks {
			if t.ID == taskID {
				t.Comments = append(t.Comments, Comment{
					ID:         newID(),
					Author:     author,
					Body:       body,
					Files:      files,
					EmailDraft: draft,
					Changes:    changes,
					CreatedAt:  time.Now(),
				})
				if author == "agent" {
					t.HasUnread = true
				}
				target = t
				break
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// updateEmailDraft sets the status (and optionally SentAt) on the first pending draft found.
func (s *Store) updateEmailDraft(taskID, status string) {
	fresh, _ := mutateStore(func(fresh *Store) {
		now := time.Now()
		for _, t := range fresh.Tasks {
			if t.ID != taskID {
				continue
			}
			for i := range t.Comments {
				d := t.Comments[i].EmailDraft
				if d != nil && d.Status == "pending" {
					d.Status = status
					if status == "sent" {
						d.SentAt = &now
					}
					return
				}
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
}

// pendingChanges returns the first pending sandbox change set on a task, or
// nil. Only one run can be awaiting review at a time.
func (s *Store) pendingChanges(taskID string) *ChangeSet {
	for _, t := range s.Tasks {
		if t.ID != taskID {
			continue
		}
		for _, c := range t.Comments {
			if c.Changes != nil && c.Changes.Status == "pending" {
				return c.Changes
			}
		}
	}
	return nil
}

// updateChangeSet moves a change set to approved/rejected and records when it
// was resolved. It returns the fresh task (or nil if not found).
func (s *Store) updateChangeSet(taskID, changeID, status string) *Task {
	var target *Task
	fresh, _ := mutateStore(func(fresh *Store) {
		now := time.Now()
		for _, t := range fresh.Tasks {
			if t.ID != taskID {
				continue
			}
			for i := range t.Comments {
				cs := t.Comments[i].Changes
				if cs != nil && cs.ID == changeID {
					cs.Status = status
					cs.AppliedAt = &now
					target = t
					return
				}
			}
		}
	})
	if fresh != nil {
		s.Tasks = fresh.Tasks
	}
	return target
}

// pendingDraft returns the first pending email draft on a task, or nil.
func (s *Store) pendingDraft(taskID string) *EmailDraft {
	for _, t := range s.Tasks {
		if t.ID != taskID {
			continue
		}
		for _, c := range t.Comments {
			if c.EmailDraft != nil && c.EmailDraft.Status == "pending" {
				return c.EmailDraft
			}
		}
	}
	return nil
}
