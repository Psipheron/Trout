package main

import "testing"

func TestWebLinksStripsTrailingPunctuation(t *testing.T) {
	got := webLinks("Join https://zoom.us/j/123). Then https://example.com/docs.")
	if len(got) != 2 {
		t.Fatalf("webLinks = %v, want two", got)
	}
	if got[0] != "https://zoom.us/j/123" || got[1] != "https://example.com/docs" {
		t.Fatalf("webLinks = %v", got)
	}
}

func TestCalendarJoinLinkPrefersHangoutLink(t *testing.T) {
	ev := calendarEvent{
		HangoutLink: "https://meet.google.com/abc-defg-hij",
		ConferenceData: calendarConferenceData{EntryPoints: []calendarEntryPoint{
			{URI: "https://zoom.us/j/123", EntryPointType: "video"},
		}},
	}
	if got := calendarJoinLink(ev); got != "https://meet.google.com/abc-defg-hij" {
		t.Fatalf("join = %q, want the Hangout link", got)
	}
}

func TestCalendarJoinLinkUsesVideoEntryPoint(t *testing.T) {
	ev := calendarEvent{
		ConferenceData: calendarConferenceData{EntryPoints: []calendarEntryPoint{
			{URI: "https://calendar.google.com/event?eid=1", EntryPointType: "more"},
			{URI: "www.zoom.us/j/123", EntryPointType: "video"},
		}},
	}
	if got := calendarJoinLink(ev); got != "https://www.zoom.us/j/123" {
		t.Fatalf("join = %q, want the video entry point", got)
	}
}

func TestCalendarJoinLinkIgnoresNonVideoEntryPoints(t *testing.T) {
	ev := calendarEvent{
		ConferenceData: calendarConferenceData{EntryPoints: []calendarEntryPoint{
			{URI: "https://calendar.google.com/event?eid=1", EntryPointType: "more"},
		}},
	}
	if got := calendarJoinLink(ev); got != "" {
		t.Fatalf("join = %q, want empty", got)
	}
}
