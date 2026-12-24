package main

import (
	"strings"
	"testing"
)

func TestToolAllowlistByCategory(t *testing.T) {
	cases := []struct {
		category Category
		tool     string
		want     bool
	}{
		{CategoryPending, "read_file", false},
		{CategoryPending, "list_calendar_events", false},

		{CategoryEmail, "read_file", false},
		{CategoryEmail, "search_files", false},
		{CategoryEmail, "run_command", false},
		{CategoryEmail, "web_search", false},
		{CategoryEmail, "list_calendar_events", true},
		{CategoryEmail, "create_calendar_event", true},
		{CategoryEmail, "update_calendar_event", true},

		{CategoryCalendar, "list_calendar_events", true},
		{CategoryCalendar, "create_calendar_event", true},
		{CategoryCalendar, "update_calendar_event", true},
		{CategoryCalendar, "read_file", false},
		{CategoryCalendar, "search_files", false},
		{CategoryCalendar, "run_command", false},
		{CategoryCalendar, "web_search", false},

		{CategoryCoding, "read_file", true},
		{CategoryCoding, "search_files", true},
		{CategoryCoding, "run_command", true},
		{CategoryCoding, "list_calendar_events", false},

		{CategoryOther, "read_file", true},
		{CategoryOther, "list_calendar_events", true},
	}
	for _, tc := range cases {
		if got := toolAllowedForCategory(tc.category, tc.tool); got != tc.want {
			t.Errorf("toolAllowedForCategory(%s, %s) = %v, want %v", tc.category, tc.tool, got, tc.want)
		}
	}
}

func TestToolSchemasAreCategoryScoped(t *testing.T) {
	if got := toolSchemasForCategory(CategoryPending); len(got) != 0 {
		t.Fatalf("pending task exposed %d tools, want none", len(got))
	}

	assertCalendarOnly := func(category Category) {
		t.Helper()
		schemas := toolSchemasForCategory(category)
		if len(schemas) != len(calendarTools) {
			t.Fatalf("%s task exposed %d tools, want %d", category, len(schemas), len(calendarTools))
		}
		for _, schema := range schemas {
			if !calendarTools[schema.Name] {
				t.Errorf("%s task exposed out-of-scope tool %q", category, schema.Name)
			}
		}
	}
	assertCalendarOnly(CategoryEmail)
	assertCalendarOnly(CategoryCalendar)

	coding := toolSchemasForCategory(CategoryCoding)
	if len(coding) == 0 {
		t.Fatal("coding task exposed no tools")
	}
	for _, schema := range coding {
		if calendarTools[schema.Name] {
			t.Errorf("coding task exposed calendar tool %q", schema.Name)
		}
	}

	all := toolSchemasForCategory(CategoryOther)
	if len(all) != len(toolSchemas) {
		t.Fatalf("other task exposed %d tools, want all %d", len(all), len(toolSchemas))
	}
}

func TestCalendarAllowlistNamesMatchSchemas(t *testing.T) {
	known := map[string]bool{}
	for _, schema := range toolSchemas {
		known[schema.Name] = true
	}
	for name := range calendarTools {
		if !known[name] {
			t.Errorf("calendar allowlist references unknown tool %q", name)
		}
	}
}

func TestDispatchBlocksOutOfScopeTool(t *testing.T) {
	e := newTestExecutor(t)
	e.category = CategoryEmail

	called := false
	e.OnToolCall = func(string) { called = true }

	_, err := e.Dispatch("read_file", map[string]any{"path": "secret.txt"})
	if err == nil {
		t.Fatal("email task was allowed to call read_file")
	}
	if !strings.Contains(err.Error(), "out of scope") {
		t.Fatalf("unexpected error: %v", err)
	}
	if called {
		t.Fatal("blocked tool should not be reported as agent activity")
	}

	e.category = CategoryPending
	_, err = e.Dispatch("run_command", map[string]any{"command": "pwd"})
	if err == nil || !strings.Contains(err.Error(), "not classified") {
		t.Fatalf("pending task command error = %v", err)
	}
}

func TestAgentLoopRequiresClassification(t *testing.T) {
	_, _, err := callLLMLoop(&Config{}, &Task{}, &Executor{category: CategoryPending})
	if err == nil || !strings.Contains(err.Error(), "classified") {
		t.Fatalf("pending callLLMLoop error = %v", err)
	}
}
