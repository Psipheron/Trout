package main

import (
	"testing"
)

func TestParseClassification(t *testing.T) {
	tests := []struct {
		raw  string
		want Category
	}{
		{`{"category":"email","project_path":""}`, CategoryEmail},
		{"```json\n{\"category\":\"coding\",\"project_path\":\"\"}\n```", CategoryCoding},
		{`{"category":"calendar"}`, CategoryCalendar},
		{`{"category":"something-else"}`, CategoryOther},
	}
	for _, tt := range tests {
		got, err := parseClassification(tt.raw)
		if err != nil {
			t.Fatalf("parse %q: %v", tt.raw, err)
		}
		if got.Category != tt.want {
			t.Errorf("parse %q = %q, want %q", tt.raw, got.Category, tt.want)
		}
	}
	if _, err := parseClassification("no json here"); err == nil {
		t.Fatal("expected error for non-JSON classifier output")
	}
	res, err := parseClassification(`{"category":"coding","project_name":"qwen-metal-rs"}`)
	if err != nil || res.Name != "qwen-metal-rs" || res.Category != CategoryCoding {
		t.Fatalf("project_name parse = %+v, %v", res, err)
	}
}

func TestParseClassificationProjectURL(t *testing.T) {
	tests := []struct {
		name string
		raw  string
		want string
	}{
		{
			name: "explicit project_url",
			raw:  `{"category":"coding","project_url":"https://github.com/Psipheron/Trout"}`,
			want: "https://github.com/Psipheron/Trout",
		},
		{
			name: "url in project_path",
			raw:  `{"category":"coding","project_path":"https://github.com/Psipheron/Trout"}`,
			want: "https://github.com/Psipheron/Trout",
		},
		{
			name: "www gets https",
			raw:  `{"category":"coding","project_url":"www.example.com/repo"}`,
			want: "https://www.example.com/repo",
		},
		{
			name: "non-web url is dropped",
			raw:  `{"category":"coding","project_url":"javascript:alert(1)"}`,
			want: "",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := parseClassification(tt.raw)
			if err != nil {
				t.Fatalf("parse %q: %v", tt.raw, err)
			}
			if got.URL != tt.want {
				t.Fatalf("URL = %q, want %q", got.URL, tt.want)
			}
		})
	}
}

func TestTaskTabs(t *testing.T) {
	store := &Store{Tasks: []*Task{
		{ID: "e", Category: CategoryEmail},
		{ID: "c", Category: CategoryCoding},
		{ID: "k", Category: CategoryCalendar},
		{ID: "o", Category: CategoryOther},
		{ID: "p", Category: CategoryPending},
	}}
	cases := []struct {
		tab  tabKind
		want []string
	}{
		{tabEmail, []string{"e"}},
		{tabCoding, []string{"c"}},
		{tabCalendar, []string{"k"}},
		{tabOther, []string{"o", "p"}},
	}
	for _, tc := range cases {
		m := listModel{store: store, tab: tc.tab}
		got := m.visibleTasks()
		if len(got) != len(tc.want) {
			t.Fatalf("tab %d: got %d tasks, want %d", tc.tab, len(got), len(tc.want))
		}
		for i := range got {
			if got[i].ID != tc.want[i] {
				t.Errorf("tab %d: task %d = %q, want %q", tc.tab, i, got[i].ID, tc.want[i])
			}
		}
	}
}

func TestEmailTaskGetsEmailCategory(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	task := store.addEmailTask("Subject", "body", nil)
	if task.Category != CategoryEmail {
		t.Fatalf("Gmail task category = %q, want email", task.Category)
	}
	manual := store.addTask("Manual", "")
	if effectiveCategory(manual) != CategoryPending {
		t.Fatalf("manual task category = %q, want pending", effectiveCategory(manual))
	}
}

func TestSmeltScreenName(t *testing.T) {
	if got := smeltScreenName("abc123"); got != "trout-abc123" {
		t.Fatalf("screen name = %q", got)
	}
}
