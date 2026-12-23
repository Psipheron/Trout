package main

import "fmt"

// calendarTools are the only tools exposed to the calendar agent.
var calendarTools = map[string]bool{
	"list_calendar_events":  true,
	"create_calendar_event": true,
	"update_calendar_event": true,
}

// toolAllowedForCategory is the hard security boundary for tool use.
// Hiding a tool from the model is not enough: Executor.Dispatch calls this
// for every call, including a tool name the model guessed from earlier
// context.
func toolAllowedForCategory(category Category, tool string) bool {
	switch category {
	case CategoryPending:
		// A task must be classified before it can do anything.
		return false
	case CategoryEmail:
		// Email tasks only produce a reviewable draft. They must never read
		// files, search the host, run commands, or act on the calendar.
		return false
	case CategoryCalendar:
		return calendarTools[tool]
	case CategoryCoding:
		// Coding normally runs through smelt. If trout falls back to its own
		// executor, file, shell, search, web, and import tools are in scope;
		// calendar tools are not.
		return !calendarTools[tool]
	default:
		return true
	}
}

func categoryOutOfScopeError(category Category, tool string) error {
	if category == CategoryPending {
		return fmt.Errorf("BLOCKED: task is not classified yet — tool %q cannot run", tool)
	}
	return fmt.Errorf(
		"BLOCKED: tool %q is out of scope for %s tasks",
		tool, categoryLabel(category),
	)
}
