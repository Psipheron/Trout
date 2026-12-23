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
