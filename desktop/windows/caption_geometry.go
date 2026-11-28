package main

const (
	captionHeightDIP = 32
	hitCaption       = 2
	hitSystemMenu    = 3
	hitMinimize      = 8
	hitClose         = 20
)

// The custom caption owns the title and controls. Keep unrelated window
// style bits, including WS_THICKFRAME, for native resizing and placement.
const nativeCaptionStyles uint32 = 0x00C00000 | 0x00080000 | 0x00020000 | 0x00010000

func customCaptionStyle(style uint32) uint32 {
	return style &^ nativeCaptionStyles
}

type captionRect struct{ left, top, right, bottom int32 }
type captionPoint struct{ x, y int32 }

func physicalPixels(logical int, dpi uint32) int32 {
	return int32((int64(logical)*int64(dpi) + 48) / 96)
}

func (r captionRect) contains(p captionPoint) bool {
	return p.x >= r.left && p.x < r.right && p.y >= r.top && p.y < r.bottom
}

func screenMousePoint(value uintptr) captionPoint {
	return captionPoint{int32(int16(value & 0xffff)), int32(int16((value >> 16) & 0xffff))}
}

func nativeResizeHit(hit int32, maximized bool) bool {
	return !maximized && hit >= 10 && hit <= 17
}

type captionGeometry struct {
	caption, icon, title captionRect
	minimize, close      captionRect
}

func makeCaptionGeometry(client captionRect, dpi uint32) captionGeometry {
	height := physicalPixels(captionHeightDIP, dpi)
	buttonWidth := physicalPixels(36, dpi)
	bar := captionRect{client.left, client.top - height, client.right, client.top}
	closeRect := captionRect{bar.right - buttonWidth, bar.top, bar.right, bar.bottom}
	minRect := captionRect{closeRect.left - buttonWidth, bar.top, closeRect.left, bar.bottom}
	iconSize := physicalPixels(16, dpi)
	iconLeft := bar.left + physicalPixels(12, dpi)
	iconTop := bar.top + (height-iconSize)/2
	icon := captionRect{iconLeft, iconTop, iconLeft + iconSize, iconTop + iconSize}
	return captionGeometry{
		caption: bar, icon: icon,
		title:    captionRect{icon.right + physicalPixels(8, dpi), bar.top, minRect.left - physicalPixels(8, dpi), bar.bottom},
		minimize: minRect, close: closeRect,
	}
}

func (g captionGeometry) hit(p captionPoint) int32 {
	for _, button := range []struct {
		rect captionRect
		hit  int32
	}{{g.close, hitClose}, {g.minimize, hitMinimize}, {g.icon, hitSystemMenu}} {
		if button.rect.contains(p) {
			return button.hit
		}
	}
	if g.caption.contains(p) {
		return hitCaption
	}
	return 0
}
