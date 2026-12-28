package main

import (
	"fmt"
	"strings"
)

// TabConfig describes one task-list tab. Built-in tabs have fixed categories;
// custom tabs can be added by the user. RestrictTools/Tools let a tab expose
// only a subset of the tools its category normally permits, and Model overrides
// the global model for work created in the tab.
type TabConfig struct {
	ID            string   `json:"id"`
	Name          string   `json:"name"`
	Category      Category `json:"category,omitempty"`
	Model         string   `json:"model,omitempty"`
	RestrictTools bool     `json:"restrict_tools,omitempty"`
	Tools         []string `json:"tools,omitempty"`
	Builtin       bool     `json:"builtin,omitempty"`
}

const (
	tabIDEmail     = "email"
	tabIDCoding    = "coding"
	tabIDCalendar  = "calendar"
	tabIDOther     = "other"
	tabIDConductor = "conductor"
)

func defaultTabs() []TabConfig {
	return []TabConfig{
		{ID: tabIDEmail, Name: "Email", Category: CategoryEmail, Builtin: true},
		{ID: tabIDCoding, Name: "Coding", Category: CategoryCoding, Builtin: true},
		{ID: tabIDCalendar, Name: "Calendar", Category: CategoryCalendar, Builtin: true},
		{ID: tabIDOther, Name: "Other", Category: CategoryOther, Builtin: true},
		{ID: tabIDConductor, Name: "Conductor", Builtin: true},
	}
}

func builtinTabID(kind tabKind) string {
	switch kind {
	case tabEmail:
		return tabIDEmail
	case tabCoding:
		return tabIDCoding
	case tabCalendar:
		return tabIDCalendar
	case tabConductor:
		return tabIDConductor
	default:
		return tabIDOther
	}
}

func normalizeTabs(tabs []TabConfig) []TabConfig {
	byID := make(map[string]TabConfig, len(tabs))
	for _, tab := range tabs {
		if tab.ID == "" {
			continue
		}
		byID[tab.ID] = tab
	}

	out := make([]TabConfig, 0, len(tabs)+len(defaultTabs()))
	for _, builtin := range defaultTabs() {
		tab, ok := byID[builtin.ID]
		if !ok {
			out = append(out, builtin)
			continue
		}
		tab.Builtin = true
		tab.Category = builtin.Category
		if strings.TrimSpace(tab.Name) == "" {
			tab.Name = builtin.Name
		}
		tab.Name = strings.TrimSpace(tab.Name)
		tab.Model = strings.TrimSpace(tab.Model)
		tab.Tools = normalizeToolList(tab.Tools)
		out = append(out, tab)
		delete(byID, builtin.ID)
	}

	seen := make(map[string]bool, len(out))
	for _, tab := range out {
		seen[tab.ID] = true
	}
	for _, tab := range tabs {
		if tab.Builtin {
			continue
		}
		if tab.ID == "" || seen[tab.ID] {
			continue
		}
		tab.Builtin = false
		tab.Name = strings.TrimSpace(tab.Name)
		if tab.Name == "" {
			tab.Name = "Custom tab"
		}
		tab.Category = normalizeTabCategory(tab.Category)
		tab.Model = strings.TrimSpace(tab.Model)
		tab.Tools = normalizeToolList(tab.Tools)
		out = append(out, tab)
		seen[tab.ID] = true
	}
	return out
}

func normalizeTabCategory(category Category) Category {
	switch category {
	case CategoryEmail, CategoryCoding, CategoryCalendar, CategoryOther, CategoryPending:
		return category
	case "":
		return CategoryPending // auto: let the classifier decide
	default:
		return CategoryOther
	}
}

func normalizeToolList(tools []string) []string {
	if len(tools) == 0 {
		return nil
	}
	seen := make(map[string]bool, len(tools))
	out := make([]string, 0, len(tools))
	for _, name := range tools {
		name = strings.TrimSpace(name)
		if name == "" || seen[name] || !knownTool(name) {
			continue
		}
		seen[name] = true
		out = append(out, name)
	}
	return out
}

func knownTool(name string) bool {
	for _, schema := range toolSchemas {
		if schema.Name == name {
			return true
		}
	}
	return false
}

func nextTabID(tabs []TabConfig) string {
	for n := 1; ; n++ {
		id := fmt.Sprintf("tab-%d", n)
		found := false
		for _, tab := range tabs {
			if tab.ID == id {
				found = true
				break
			}
		}
		if !found {
			return id
		}
	}
}

func (c *Config) tabByID(id string) (TabConfig, bool) {
	if c == nil {
		return TabConfig{}, false
	}
	for _, tab := range c.Tabs {
		if tab.ID == id {
			return tab, true
		}
	}
	return TabConfig{}, false
}

func (c *Config) tabForCategory(category Category) TabConfig {
	if c != nil {
		for _, tab := range c.Tabs {
			if tab.Builtin && tab.Category == category {
				return tab
			}
		}
		// Pending tasks live with the built-in Other tab until classification.
		if category == CategoryPending || category == "" {
			if tab, ok := c.tabByID(tabIDOther); ok {
				return tab
			}
		}
	}
	for _, tab := range defaultTabs() {
		if tab.Category == category {
			return tab
		}
	}
	return defaultTabs()[tabOther]
}

func (c *Config) tabForTask(task *Task) TabConfig {
	if c != nil && task != nil && task.TabID != "" {
		if tab, ok := c.tabByID(task.TabID); ok {
			return tab
		}
	}
	if task == nil {
		return defaultTabs()[tabOther]
	}
	return c.tabForCategory(effectiveCategory(task))
}

func (c *Config) conductorTab() TabConfig {
	if c != nil {
		if tab, ok := c.tabByID(tabIDConductor); ok {
			return tab
		}
	}
	return defaultTabs()[tabConductor]
}

func (c *Config) upsertTab(tab TabConfig) {
	if c == nil {
		return
	}
	tab.Name = strings.TrimSpace(tab.Name)
	if tab.ID == "" {
		tab.ID = nextTabID(c.Tabs)
	}
	for i, existing := range c.Tabs {
		if existing.ID == tab.ID {
			c.Tabs[i] = tab
			c.Tabs = normalizeTabs(c.Tabs)
			return
		}
	}
	c.Tabs = normalizeTabs(append(c.Tabs, tab))
}

func (c *Config) removeTab(id string) bool {
	if c == nil {
		return false
	}
	for _, tab := range c.Tabs {
		if tab.ID == id && tab.Builtin {
			return false
		}
	}
	out := c.Tabs[:0]
	removed := false
	for _, tab := range c.Tabs {
		if tab.ID == id {
			removed = true
			continue
		}
		out = append(out, tab)
	}
	c.Tabs = normalizeTabs(out)
	return removed
}

func (c *Config) customTabs() []TabConfig {
	if c == nil {
		return nil
	}
	var out []TabConfig
	for _, tab := range c.Tabs {
		if !tab.Builtin {
			out = append(out, tab)
		}
	}
	return out
}

func categoryMatchesTab(category, taskCategory Category) bool {
	if category == CategoryOther {
		return taskCategory == CategoryOther || taskCategory == CategoryPending
	}
	return category == taskCategory
}

// taskInTabConfig reports whether a task belongs in the tab. Tasks explicitly
// assigned to a custom tab stay there even after classification; tasks without
// a tab follow their category into the matching built-in tab.
func taskInTabConfig(tab TabConfig, task *Task) bool {
	if task == nil || tab.ID == tabIDConductor {
		return false
	}
	if task.TabID != "" {
		return task.TabID == tab.ID
	}
	if !tab.Builtin {
		return false
	}
	return categoryMatchesTab(tab.Category, effectiveCategory(task))
}

func tabCategoryLabel(tab TabConfig) string {
	if tab.ID == tabIDConductor {
		return "assistant"
	}
	if tab.Category == CategoryPending || tab.Category == "" {
		return "Auto"
	}
	label := categoryLabel(tab.Category)
	if label == "" {
		return "Other"
	}
	return strings.ToUpper(label[:1]) + label[1:]
}

func tabModelLabel(tab TabConfig, cfg *Config) string {
	if strings.TrimSpace(tab.Model) != "" {
		return tab.Model
	}
	if cfg != nil && strings.TrimSpace(cfg.Model) != "" {
		return cfg.Model + " (global)"
	}
	return "global"
}

func tabToolsLabel(tab TabConfig, category Category) string {
	if tab.ID == tabIDConductor {
		return "fixed"
	}
	if !tab.RestrictTools {
		return "default"
	}
	if len(tab.Tools) == 0 {
		return "none"
	}
	if len(tab.Tools) <= 3 {
		return strings.Join(tab.Tools, ", ")
	}
	return fmt.Sprintf("%d tools", len(tab.Tools))
}

// tabAllowsTool reports whether a category and an optional tab restriction
// both permit a tool.
func tabAllowsTool(tab *TabConfig, category Category, name string) bool {
	if !toolAllowedForCategory(category, name) {
		return false
	}
	if tab == nil || !tab.RestrictTools {
		return true
	}
	for _, tool := range tab.Tools {
		if tool == name {
			return true
		}
	}
	return false
}

func configForTab(cfg *Config, tab TabConfig) *Config {
	if cfg == nil || strings.TrimSpace(tab.Model) == "" {
		return cfg
	}
	clone := *cfg
	clone.Model = strings.TrimSpace(tab.Model)
	return &clone
}

func configForTask(cfg *Config, task *Task) *Config {
	if cfg == nil || task == nil {
		return cfg
	}
	return configForTab(cfg, cfg.tabForTask(task))
}
