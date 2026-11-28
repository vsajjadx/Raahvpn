package main

import "testing"

func TestCaptionKeepsButtonsAndTitleWithinReservedStrip(t *testing.T) {
	for _, dpi := range []uint32{96, 120, 144, 168, 192, 240} {
		for _, width := range []int{338, 368, 900} {
			frame := physicalPixels(8, dpi)
			client := captionRect{frame, frame + physicalPixels(32, dpi), frame + physicalPixels(width, dpi), frame + physicalPixels(32+252, dpi)}
			g := makeCaptionGeometry(client, dpi)
			if g.caption.bottom != client.top || g.caption.bottom-g.caption.top != physicalPixels(32, dpi) {
				t.Fatalf("bad reserved strip at DPI %d", dpi)
			}
			if g.title.right <= g.title.left || g.icon.right >= g.title.left || g.title.right >= g.minimize.left {
				t.Fatalf("overlapping title/buttons at DPI %d width %d", dpi, width)
			}
			for _, button := range []struct {
				r   captionRect
				hit int32
			}{{g.minimize, hitMinimize}, {g.close, hitClose}} {
				p := captionPoint{(button.r.left + button.r.right) / 2, (button.r.top + button.r.bottom) / 2}
				if !g.caption.contains(p) || g.hit(p) != button.hit {
					t.Fatalf("button hit mismatch at DPI %d", dpi)
				}
			}
			if g.minimize.right != g.close.left || g.close.right != g.caption.right {
				t.Fatal("expected two adjacent caption controls")
			}
			if g.hit(captionPoint{0, g.caption.top + 1}) != 0 || g.hit(captionPoint{g.close.right, client.top}) != 0 {
				t.Fatal("caption captured native border/client content")
			}
		}
	}
}

func TestCaptionHitCoordinatesSupportNegativeMonitors(t *testing.T) {
	x, y := int16(-1750), int16(-280)
	value := uintptr(uint16(x)) | uintptr(uint16(y))<<16
	p := screenMousePoint(value)
	if p.x != -1750 || p.y != -280 {
		t.Fatalf("screen coordinate sign lost: %+v", p)
	}
	origin := captionPoint{-1920, -320}
	local := captionPoint{p.x - origin.x, p.y - origin.y}
	if local.x != 170 || local.y != 40 {
		t.Fatalf("wrong local point: %+v", local)
	}
}

func TestCaptionPreservesResizeOnlyForRestoredWindows(t *testing.T) {
	for hit := int32(10); hit <= 17; hit++ {
		if !nativeResizeHit(hit, false) || nativeResizeHit(hit, true) {
			t.Fatalf("bad resize behavior for hit %d", hit)
		}
	}
	for _, hit := range []int32{hitCaption, hitMinimize, hitClose, 1} {
		if nativeResizeHit(hit, false) {
			t.Fatalf("non-border hit treated as resize: %d", hit)
		}
	}
}
