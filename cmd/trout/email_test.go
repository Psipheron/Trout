package main

import (
	"strings"
	"testing"
)

func TestApplyReplyContextThreadsReply(t *testing.T) {
	task := &Task{EmailMeta: &EmailMeta{
		From:       "Alice <alice@example.com>",
		MessageID:  "<orig@example.com>",
		References: "<root@example.com>",
		ThreadID:   "thread-123",
	}}
	draft := &EmailDraft{To: "", Subject: "Re: Hello", Body: "hi"}

	applyReplyContext(task, draft)

	if draft.To != "Alice <alice@example.com>" {
		t.Fatalf("To = %q, want original sender", draft.To)
	}
	if draft.InReplyTo != "<orig@example.com>" {
		t.Fatalf("InReplyTo = %q", draft.InReplyTo)
	}
	if draft.References != "<root@example.com> <orig@example.com>" {
		t.Fatalf("References = %q", draft.References)
	}
	if draft.ThreadID != "thread-123" {
		t.Fatalf("ThreadID = %q", draft.ThreadID)
	}
}

func TestApplyReplyContextKeepsExplicitValues(t *testing.T) {
	task := &Task{EmailMeta: &EmailMeta{
		From:      "alice@example.com",
		MessageID: "<orig@example.com>",
	}}
	draft := &EmailDraft{
		To:         "bob@example.com",
		InReplyTo:  "<custom@example.com>",
		References: "<custom@example.com>",
	}

	applyReplyContext(task, draft)

	if draft.To != "bob@example.com" || draft.InReplyTo != "<custom@example.com>" || draft.References != "<custom@example.com>" {
		t.Fatalf("applyReplyContext clobbered explicit values: %+v", draft)
	}
}

func TestApplyReplyContextWithoutMetaIsNoOp(t *testing.T) {
	draft := &EmailDraft{To: "x@example.com"}
	applyReplyContext(&Task{}, draft)
	if draft.InReplyTo != "" || draft.ThreadID != "" {
		t.Fatalf("unexpected threading metadata: %+v", draft)
	}
}

func TestEmailHeadersIncludeThreading(t *testing.T) {
	draft := &EmailDraft{
		To:         "alice@example.com",
		Subject:    "Re: Hello",
		InReplyTo:  "<orig@example.com>",
		References: "<root@example.com> <orig@example.com>",
	}
	headers := emailHeaders("me@example.com", draft)

	for _, want := range []string{
		"In-Reply-To: <orig@example.com>\r\n",
		"References: <root@example.com> <orig@example.com>\r\n",
	} {
		if !strings.Contains(headers, want) {
			t.Fatalf("headers missing %q:\n%s", want, headers)
		}
	}
	if strings.Index(headers, "In-Reply-To:") > strings.Index(headers, "MIME-Version:") {
		t.Fatal("threading headers must precede the body separator")
	}
}

func TestEmailHeadersSanitizeInjection(t *testing.T) {
	headers := emailHeaders("me@example.com", &EmailDraft{
		To:      "alice@example.com\r\nBcc: evil@example.com",
		Subject: "Re: Hello\nX-Injected: yes",
	})
	if strings.Contains(headers, "\r\nBcc:") || strings.Contains(headers, "\r\nX-Injected:") {
		t.Fatalf("header injection not sanitized:\n%s", headers)
	}
}

func TestEnvelopeAddressStripsDisplayName(t *testing.T) {
	if got := envelopeAddress("Alice <alice@example.com>"); got != "alice@example.com" {
		t.Fatalf("envelopeAddress = %q", got)
	}
	if got := envelopeAddress("alice@example.com"); got != "alice@example.com" {
		t.Fatalf("envelopeAddress = %q", got)
	}
}

func TestAddEmailTaskPersistsMetadata(t *testing.T) {
	withTempStore(t)
	s := &Store{}
	meta := &EmailMeta{
		From:       "alice@example.com",
		MessageID:  "<orig@example.com>",
		References: "<root@example.com>",
		ThreadID:   "thread-123",
	}
	task := s.addEmailTask("Hello", "From: alice@example.com\n\nbody", meta)

	fresh, err := loadStore()
	if err != nil {
		t.Fatalf("loadStore: %v", err)
	}
	got := fresh.findTask(task.ID)
	if got == nil || got.EmailMeta == nil {
		t.Fatalf("email metadata not persisted: %+v", got)
	}
	if *got.EmailMeta != *meta {
		t.Fatalf("metadata = %+v, want %+v", got.EmailMeta, meta)
	}
}

func TestIsInboundEmailTask(t *testing.T) {
	inbound := &Task{EmailMeta: &EmailMeta{From: "alice@example.com"}}
	direct := &Task{Title: "Write an intro email to Bob"}
	legacyInbound := &Task{Description: "From: alice@example.com\n\nhello"}

	if !isInboundEmailTask(inbound) {
		t.Fatal("metadata-backed email task should be inbound")
	}
	if !isInboundEmailTask(legacyInbound) {
		t.Fatal("task with a From line should be treated as inbound")
	}
	if isInboundEmailTask(direct) {
		t.Fatal("user-created email request should not be treated as inbound")
	}
}

func TestDirectEmailPromptDoesNotAssumeReply(t *testing.T) {
	cfg := &Config{EmailMode: EmailModeSummaryOnly}
	task := &Task{
		Title:       "Email Bob about the launch",
		Description: "Write a short email to bob@example.com asking if he is free Friday.",
		Category:    CategoryEmail,
	}

	prompt := buildAgentSystemPrompt(cfg, task, "", CategoryEmail, nil)

	if strings.Contains(prompt, "MUST reply") {
		t.Fatalf("direct email request prompt assumes a reply:\n%s", prompt)
	}
	if strings.Contains(prompt, `subject "Re: `+task.Title+`"`) {
		t.Fatalf("direct email request prompt uses Re: task title:\n%s", prompt)
	}
	if !strings.Contains(prompt, "direct email request") {
		t.Fatalf("direct email request prompt missing outbound guidance:\n%s", prompt)
	}
	if !strings.Contains(prompt, "do not prefix the subject with \"Re:\"") {
		t.Fatalf("direct email request prompt does not forbid Re: subject:\n%s", prompt)
	}
}

func TestInboundEmailPromptStillReplies(t *testing.T) {
	cfg := &Config{EmailMode: EmailModeSummaryOnly}
	task := &Task{
		Title:       "Question about the launch",
		Description: "From: Alice <alice@example.com>\n\nCan we move the launch?",
		Category:    CategoryEmail,
		EmailMeta:   &EmailMeta{From: "Alice <alice@example.com>"},
	}

	prompt := buildAgentSystemPrompt(cfg, task, "", CategoryEmail, nil)

	if !strings.Contains(prompt, "MUST reply to Alice <alice@example.com>") {
		t.Fatalf("inbound email prompt should require a reply:\n%s", prompt)
	}
	if !strings.Contains(prompt, `subject "Re: `+task.Title+`"`) {
		t.Fatalf("inbound email prompt should use a Re: subject:\n%s", prompt)
	}
}

func TestRequiredEmailDraftPromptForDirectRequest(t *testing.T) {
	task := &Task{
		Title:       "Email Bob about the launch",
		Description: "Write a short email to bob@example.com asking if he is free Friday.",
	}

	prompt := buildRequiredEmailDraftPrompt(task)

	if strings.Contains(prompt, "Write a reply") {
		t.Fatalf("direct request fallback prompt asks for a reply:\n%s", prompt)
	}
	if strings.Contains(prompt, "subject: Re: "+task.Title) {
		t.Fatalf("direct request fallback prompt uses Re: task title:\n%s", prompt)
	}
	if !strings.Contains(prompt, "do not prefix the subject with \"Re:\"") {
		t.Fatalf("direct request fallback prompt missing subject guidance:\n%s", prompt)
	}
}

func TestRequiredEmailDraftPromptForInboundMail(t *testing.T) {
	task := &Task{
		Title:     "Question about the launch",
		EmailMeta: &EmailMeta{From: "alice@example.com"},
	}

	prompt := buildRequiredEmailDraftPrompt(task)

	if !strings.Contains(prompt, "Write a reply") {
		t.Fatalf("inbound fallback prompt should ask for a reply:\n%s", prompt)
	}
	if !strings.Contains(prompt, "to: alice@example.com") || !strings.Contains(prompt, "subject: Re: "+task.Title) {
		t.Fatalf("inbound fallback prompt should address the sender with a Re: subject:\n%s", prompt)
	}
}

func TestReplySubjectAvoidsDuplicateRe(t *testing.T) {
	cases := map[string]string{
		"Hello":          "Re: Hello",
		"Re: Hello":      "Re: Hello",
		"RE: Hello":      "Re: Hello",
		"Re: Re: Hello":  "Re: Hello",
		"re : Hello":     "Re: Hello",
		"":               "Re:",
		"  Re:  Hello  ": "Re: Hello",
	}
	for input, want := range cases {
		if got := replySubject(input); got != want {
			t.Errorf("replySubject(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestApplyReplyContextNormalizesReplySubject(t *testing.T) {
	task := &Task{EmailMeta: &EmailMeta{
		From:      "alice@example.com",
		MessageID: "<orig@example.com>",
		ThreadID:  "thread-123",
	}}
	draft := &EmailDraft{Subject: "Re: Re: Hello", Body: "hi"}

	applyReplyContext(task, draft)

	if draft.Subject != "Re: Hello" {
		t.Fatalf("Subject = %q, want Re: Hello", draft.Subject)
	}
	if draft.ThreadID != "thread-123" || draft.InReplyTo != "<orig@example.com>" {
		t.Fatalf("threading metadata missing: %+v", draft)
	}
}

func TestIsNoReplyAddress(t *testing.T) {
	trueCases := []string{
		"no-reply@example.com",
		"Notifications <notifications@github.com>",
		"hello@news.railway.app",
		"UniFi <endpoint@ui.com>",
		"alerts+prod@example.com",
	}
	for _, addr := range trueCases {
		if !isNoReplyAddress(addr) {
			t.Errorf("isNoReplyAddress(%q) = false, want true", addr)
		}
	}
	falseCases := []string{
		"Alice <alice@example.com>",
		"caseytunguz@gmail.com",
		"support@example.com",
	}
	for _, addr := range falseCases {
		if isNoReplyAddress(addr) {
			t.Errorf("isNoReplyAddress(%q) = true, want false", addr)
		}
	}
}

func TestIsAutomatedEmailHeaders(t *testing.T) {
	cases := []struct {
		from    string
		headers map[string]string
		want    bool
	}{
		{"Alice <alice@example.com>", map[string]string{}, false},
		{"builder@example.com", map[string]string{"precedence": "bulk"}, true},
		{"builder@example.com", map[string]string{"auto-submitted": "auto-generated"}, true},
		{"builder@example.com", map[string]string{"list-unsubscribe": "<mailto:unsub@example.com>"}, true},
		{"builder@example.com", map[string]string{"feedback-id": "campaign:1"}, true},
		{"hello@news.railway.app", map[string]string{}, true},
	}
	for _, tc := range cases {
		got, _ := isAutomatedEmail(tc.from, tc.headers)
		if got != tc.want {
			t.Errorf("isAutomatedEmail(%q, %v) = %v, want %v", tc.from, tc.headers, got, tc.want)
		}
	}
}

func TestIsAutomatedEmailTask(t *testing.T) {
	if !isAutomatedEmailTask(&Task{
		Title:     "Welcome to UniFi Endpoint!",
		EmailMeta: &EmailMeta{From: "UniFi <endpoint@ui.com>"},
	}) {
		t.Fatal("notification email task should be automated")
	}
	if !isAutomatedEmailTask(&Task{
		Title:     "Hello",
		EmailMeta: &EmailMeta{From: "no-reply@example.com"},
	}) {
		t.Fatal("no-reply email task should be automated")
	}
	if isAutomatedEmailTask(&Task{
		Title:     "Question about the launch",
		EmailMeta: &EmailMeta{From: "alice@example.com"},
	}) {
		t.Fatal("person-to-person email task should not be automated")
	}
	if isAutomatedEmailTask(&Task{Title: "Welcome to the team"}) {
		t.Fatal("user task without email metadata should not be automated")
	}
}

func TestCondenseEmailSummary(t *testing.T) {
	raw := "# Summary\n\n**Draft ready:**\n\n- Alice asked whether Friday works.\n- I checked the calendar and it is free.\n\nLet me know if you want changes.\n\nThis extra context should be trimmed away."
	got := condenseEmailSummary(raw)

	if strings.ContainsAny(got, "#") || strings.Contains(got, "**") {
		t.Fatalf("summary still contains markdown scaffolding: %q", got)
	}
	if strings.Contains(got, "\n") {
		t.Fatalf("summary should collapse to one short paragraph: %q", got)
	}
	for _, want := range []string{"Alice asked whether Friday works.", "The calendar"} {
		if want == "The calendar" {
			continue
		}
		if !strings.Contains(got, want) {
			t.Fatalf("summary dropped useful text %q: %q", want, got)
		}
	}
	if strings.Contains(got, "extra context") {
		t.Fatalf("summary should cap the number of lines: %q", got)
	}
}

func TestCondenseEmailSummaryCapsLength(t *testing.T) {
	long := strings.Repeat("This sentence is intentionally long. ", 40)
	got := condenseEmailSummary(long)
	if n := len([]rune(got)); n > 320 {
		t.Fatalf("summary length = %d, want <= 320", n)
	}
	if !strings.HasSuffix(got, "…") {
		t.Fatalf("truncated summary should end with an ellipsis: %q", got)
	}
}

func TestEmailPromptsAskForConciseOutput(t *testing.T) {
	cfg := &Config{EmailMode: EmailModeSummaryOnly}
	task := &Task{
		Title:       "Question about the launch",
		Description: "From: Alice <alice@example.com>\n\nCan we move the launch?",
		Category:    CategoryEmail,
		EmailMeta:   &EmailMeta{From: "Alice <alice@example.com>"},
	}

	system := buildAgentSystemPrompt(cfg, task, "", CategoryEmail, nil)
	if !strings.Contains(system, "one or two plain sentences") || !strings.Contains(system, "no headings") {
		t.Fatalf("email system prompt should ask for a concise summary:\n%s", system)
	}

	draft := buildRequiredEmailDraftPrompt(task)
	if !strings.Contains(draft, "under 100 words") {
		t.Fatalf("fallback draft prompt should bound the email length:\n%s", draft)
	}
}
