package main

import "testing"

func TestClientFrameRetainsResizeStyle(t *testing.T) {
	const resize = 0x00040000
	const unrelated = 0x10000000
	if got := customCaptionStyle(nativeCaptionStyles | resize | unrelated); got != resize|unrelated {
		t.Fatalf("unexpected client frame style: %#08x", got)
	}
}
