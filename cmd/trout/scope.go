package main

import "fmt"

// calendarTools are the only tools exposed to the calendar agent.
var calendarTools = map[string]bool{
	"list_calendar_events":  true,
	"create_calendar_event": true,
	"update_calendar_event": true,
}

// skillTools read and execute user-installed .qmd skills. They can run shell
// commands, so they follow the same scope as file/shell tools: available to
// coding and general tasks, never to email, calendar, or unclassified tasks.
var skillTools = map[string]bool{
	"list_skills": true,
	"run_skill":   true,
}

// toolAllowedForCategory is the hard security boundary for tool use.
// Hiding a tool from the model is not enough: Executor.Dispatch calls this
// for every call, including a tool name the model guessed from earlier
// context.
func toolAllowedForCategory(category Category, tool string) bool {
	if skillTools[tool] {
		return category == CategoryCoding || category == CategoryOther
	}
	switch category {
	case CategoryPending:
		// A task must be classified before it can do anything.
		return false
	case CategoryEmail:
		// Email tasks can use the calendar to check availability and turn
		// scheduling requests into events, but they must never read files,
		// search the host, run commands, or browse.
		return calendarTools[tool]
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
