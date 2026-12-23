package main

import (
	"bytes"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/mail"
	"net/smtp"
	"strings"
	"time"
)

type EmailMode string

const (
	EmailModeSummaryOnly EmailMode = "summary_only"
	EmailModeDraftWait   EmailMode = "draft_wait"
	EmailModeAutoSend    EmailMode = "auto_send"
)

var emailModes = []EmailMode{
	EmailModeSummaryOnly,
	EmailModeDraftWait,
	EmailModeAutoSend,
}

func emailModeLabel(m EmailMode) string {
	switch m {
	case EmailModeDraftWait:
		return "Draft + wait"
	case EmailModeAutoSend:
		return "Auto send"
	default:
		return "Summary only"
	}
}

func cycleEmailMode(m EmailMode, forward bool) EmailMode {
	for i, v := range emailModes {
		if v == m {
			if forward {
				return emailModes[(i+1)%len(emailModes)]
			}
			return emailModes[(i+len(emailModes)-1)%len(emailModes)]
		}
	}
	return EmailModeSummaryOnly
}

// EmailDraft is an email reply drafted by the agent and stored on a Comment.
type EmailDraft struct {
	To      string `json:"to"`
	Subject string `json:"subject"`
	Body    string `json:"body"`
	Status  string `json:"status"` // "pending" | "sent" | "rejected"

	// Threading metadata copied from the message being replied to. Without
	// these a "Re:" email starts a new conversation instead of replying.
	InReplyTo  string `json:"in_reply_to,omitempty"`
	References string `json:"references,omitempty"`
	ThreadID   string `json:"thread_id,omitempty"`

	SentAt *time.Time `json:"sent_at,omitempty"`
}

// sendEmail routes to Gmail API or SMTP based on the configured provider.
func sendEmail(cfg *Config, draft *EmailDraft) error {
	if cfg.EmailProvider == "gmail" {
		return sendEmailGmail(cfg, draft)
	}
	return sendEmailSMTP(cfg, draft)
}

// sanitizeHeader keeps model-generated values from injecting extra headers.
func sanitizeHeader(s string) string {
	return strings.NewReplacer("\r", " ", "\n", " ").Replace(s)
}

// emailHeaders builds the RFC 5322 header block, including the threading
// headers that make the message a reply rather than a new email.
func emailHeaders(from string, draft *EmailDraft) string {
	var b strings.Builder
	fmt.Fprintf(&b, "From: %s\r\n", sanitizeHeader(from))
	fmt.Fprintf(&b, "To: %s\r\n", sanitizeHeader(draft.To))
	fmt.Fprintf(&b, "Subject: %s\r\n", sanitizeHeader(draft.Subject))
	if draft.InReplyTo != "" {
		fmt.Fprintf(&b, "In-Reply-To: %s\r\n", sanitizeHeader(draft.InReplyTo))
	}
	if draft.References != "" {
		fmt.Fprintf(&b, "References: %s\r\n", sanitizeHeader(draft.References))
	}
	b.WriteString("MIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n")
	return b.String()
}

// sendEmailGmail sends via the Gmail REST API using an OAuth2 access token.
func sendEmailGmail(cfg *Config, draft *EmailDraft) error {
	token, err := getValidAccessToken(cfg)
	if err != nil {
		return err
	}

	raw := base64.URLEncoding.EncodeToString([]byte(emailHeaders(cfg.FromAddr, draft) + draft.Body))

	payload := map[string]string{"raw": raw}
	if draft.ThreadID != "" {
		// Gmail's threadId files the sent message into the original
		// conversation even if the headers alone aren't enough.
		payload["threadId"] = draft.ThreadID
	}
	body, _ := json.Marshal(payload)
	req, err := http.NewRequest("POST", "https://gmail.googleapis.com/gmail/v1/users/me/messages/send", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")

	client := &http.Client{Timeout: 30 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	if resp.StatusCode >= 300 {
		var errResp struct {
			Error struct {
				Message string `json:"message"`
			} `json:"error"`
		}
		json.NewDecoder(resp.Body).Decode(&errResp) //nolint:errcheck
		if errResp.Error.Message != "" {
			return fmt.Errorf("gmail api: %s", errResp.Error.Message)
		}
		return fmt.Errorf("gmail api: status %d", resp.StatusCode)
	}
	return nil
}

// sendEmailSMTP delivers a draft via SMTP.
// Port 465 uses implicit TLS; all others use STARTTLS via smtp.SendMail.
func sendEmailSMTP(cfg *Config, draft *EmailDraft) error {
	if cfg.SMTPHost == "" {
		return fmt.Errorf("SMTP host not configured — open config with 'c'")
	}
	if cfg.FromAddr == "" {
		return fmt.Errorf("from address not configured")
	}

	addr := fmt.Sprintf("%s:%d", cfg.SMTPHost, cfg.SMTPPort)
	from := cfg.FromAddr
	to := []string{envelopeAddress(draft.To)}
	msg := []byte(emailHeaders(from, draft) + draft.Body)

	if cfg.SMTPPort == 465 {
		return sendTLS(addr, cfg.SMTPHost, cfg.SMTPUser, cfg.SMTPPassword, from, to, msg)
	}
	auth := smtp.PlainAuth("", cfg.SMTPUser, cfg.SMTPPassword, cfg.SMTPHost)
	return smtp.SendMail(addr, auth, from, to, msg)
}

// sendTLS handles implicit TLS (port 465 / SMTPS).
func sendTLS(addr, host, user, pass, from string, to []string, msg []byte) error {
	conn, err := tls.Dial("tcp", addr, &tls.Config{ServerName: host})
	if err != nil {
		// fallback: try plain TCP if TLS dial fails (some servers)
		plain, err2 := net.Dial("tcp", addr)
		if err2 != nil {
			return err
		}
		conn2 := tls.Client(plain, &tls.Config{ServerName: host})
		if err2 := conn2.Handshake(); err2 != nil {
			return err
		}
		c2, err2 := smtp.NewClient(conn2, host)
		if err2 != nil {
			return err
		}
		return smtpSend(c2, user, pass, host, from, to, msg)
	}
	c, err := smtp.NewClient(conn, host)
	if err != nil {
		return err
	}
	return smtpSend(c, user, pass, host, from, to, msg)
}

func smtpSend(c *smtp.Client, user, pass, host, from string, to []string, msg []byte) error {
	defer c.Quit()
	if err := c.Auth(smtp.PlainAuth("", user, pass, host)); err != nil {
		return err
	}
	if err := c.Mail(from); err != nil {
		return err
	}
	for _, addr := range to {
		if err := c.Rcpt(addr); err != nil {
			return err
		}
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	defer w.Close()
	_, err = w.Write(msg)
	return err
}

// isNoReplyAddress returns true if an address string looks like an automated sender.
func isNoReplyAddress(addr string) bool {
	lower := strings.ToLower(addr)
	return strings.Contains(lower, "no-reply") ||
		strings.Contains(lower, "noreply") ||
		strings.Contains(lower, "do-not-reply") ||
		strings.Contains(lower, "donotreply")
}

// envelopeAddress extracts the bare address from a "Name <addr>" value for
// use as an SMTP envelope recipient. Falls back to the raw value.
func envelopeAddress(s string) string {
	if addr, err := mail.ParseAddress(s); err == nil {
		return addr.Address
	}
	return strings.TrimSpace(s)
}

// isNoReplySender reports whether the task came from an automated sender.
func isNoReplySender(task *Task) bool {
	return isNoReplyAddress(emailSender(task))
}

// emailSender returns the address the task's email came from, preferring the
// metadata captured at poll time and falling back to the "From:" line in the
// description for tasks created before that metadata was stored.
func emailSender(task *Task) string {
	if task.EmailMeta != nil && task.EmailMeta.From != "" {
		return task.EmailMeta.From
	}
	for _, line := range strings.Split(task.Description, "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(strings.ToLower(line), "from:") {
			return strings.TrimSpace(line[5:])
		}
	}
	return ""
}

// isInboundEmailTask reports whether the task came from a received email and
// therefore needs a threaded reply. Tasks the user creates themselves are
// outbound email requests: the agent composes a new message for them instead
// of assuming the user is replying to someone.
func isInboundEmailTask(task *Task) bool {
	return task != nil && (task.EmailMeta != nil || emailSender(task) != "")
}

// applyReplyContext copies the original message's threading metadata onto a
// drafted reply. The model only supplies to/subject/body; In-Reply-To,
// References, and Gmail's thread ID must come from the source message or the
// reply is delivered as a brand-new email in its own thread.
func applyReplyContext(task *Task, draft *EmailDraft) {
	if task == nil || draft == nil || task.EmailMeta == nil {
		return
	}
	meta := task.EmailMeta
	if draft.To == "" {
		draft.To = meta.From
	}
	if draft.InReplyTo == "" {
		draft.InReplyTo = meta.MessageID
	}
	if draft.References == "" {
		refs := strings.TrimSpace(meta.References)
		if meta.MessageID != "" {
			if refs != "" {
				refs += " "
			}
			refs += meta.MessageID
		}
		draft.References = refs
	}
	if draft.ThreadID == "" {
		draft.ThreadID = meta.ThreadID
	}
}

// buildRequiredEmailDraftPrompt asks the model for the draft block that every
// Email task must produce. Inbound mail gets a reply prompt; a user-created
// request gets an outbound prompt that does not assume it is a reply.
func buildRequiredEmailDraftPrompt(task *Task) string {
	if isInboundEmailTask(task) {
		sender := emailSender(task)
		return fmt.Sprintf(
			"Write a reply to this email task.\n\nTitle: %s\n\n%s\n\nReturn exactly:\n<!-- task-agent-email\nto: %s\nsubject: Re: %s\n---\nreply body\n-->",
			task.Title, task.Description, sender, task.Title,
		)
	}
	return fmt.Sprintf(
		"Compose the email the user asked for in this task. Choose the recipient and a fitting subject from the request; do not assume this is a reply and do not prefix the subject with \"Re:\" unless the user explicitly asks for one.\n\nTitle: %s\n\n%s\n\nReturn exactly:\n<!-- task-agent-email\nto: recipient@example.com\nsubject: A clear subject\n---\nemail body\n-->",
		task.Title, task.Description,
	)
}

// generateRequiredEmailDraft is the fallback for an email task whose main
// response omitted the draft block. Email tasks always get a draft.
func generateRequiredEmailDraft(cfg *Config, task *Task) (*EmailDraft, error) {
	sender := emailSender(task)
	inbound := isInboundEmailTask(task)
	system := "You write email messages. Return only a task-agent-email block, no prose and no code fence."
	raw, err := callLLMText(cfg, system, []llmMessage{{Role: "user", Content: buildRequiredEmailDraftPrompt(task)}})
	if err != nil {
		return nil, err
	}
	_, draft := parseEmailDraft(raw)
	if draft == nil {
		return nil, fmt.Errorf("model did not return an email draft")
	}
	if draft.To == "" && inbound {
		draft.To = sender
	}
	if draft.Subject == "" {
		if inbound {
			draft.Subject = "Re: " + task.Title
		} else {
			draft.Subject = task.Title
		}
	}
	applyReplyContext(task, draft)
	return draft, nil
}

// parseEmailDraft extracts a <!-- task-agent-email ... --> block from raw text.
// The block format is:
//
//	<!-- task-agent-email
//	to: recipient@example.com
//	subject: Re: Something
//	---
//	Body text here.
//	-->
func parseEmailDraft(raw string) (body string, draft *EmailDraft) {
	const startMarker = "<!-- task-agent-email"
	const endMarker = "-->"

	idx := strings.LastIndex(raw, startMarker)
	if idx == -1 {
		return strings.TrimSpace(raw), nil
	}

	body = strings.TrimSpace(raw[:idx])
	rest := raw[idx+len(startMarker):]
	closeIdx := strings.Index(rest, endMarker)
	if closeIdx == -1 {
		return body, nil
	}

	section := strings.TrimSpace(rest[:closeIdx])
	lines := strings.Split(section, "\n")

	d := &EmailDraft{Status: "pending"}
	bodyStart := -1
	for i, line := range lines {
		if strings.TrimSpace(line) == "---" {
			bodyStart = i + 1
			break
		}
		lower := strings.ToLower(line)
		if val, ok := strings.CutPrefix(lower, "to:"); ok {
			d.To = strings.TrimSpace(line[len("to:"):])
			_ = val
		} else if strings.HasPrefix(lower, "subject:") {
			d.Subject = strings.TrimSpace(line[len("subject:"):])
		}
	}

	if bodyStart >= 0 && bodyStart < len(lines) {
		d.Body = strings.TrimSpace(strings.Join(lines[bodyStart:], "\n"))
	}

	if d.To == "" && d.Subject == "" && d.Body == "" {
		return body, nil // malformed block — ignore
	}
	return body, d
}
