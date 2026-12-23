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

	prompt := buildAgentSystemPrompt(cfg, task, "", CategoryEmail)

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

	prompt := buildAgentSystemPrompt(cfg, task, "", CategoryEmail)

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
