package main

const (
	captionHeightDIP = 32
	hitCaption       = 2
	hitSystemMenu    = 3
	hitMinimize      = 8
	hitMaximize      = 9
	hitClose         = 20
)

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
	caption, icon, title      captionRect
	minimize, maximize, close captionRect
}

func makeCaptionGeometry(client captionRect, dpi uint32) captionGeometry {
	height := physicalPixels(captionHeightDIP, dpi)
	buttonWidth := physicalPixels(36, dpi)
	bar := captionRect{client.left, client.top - height, client.right, client.top}
	closeRect := captionRect{bar.right - buttonWidth, bar.top, bar.right, bar.bottom}
	maxRect := captionRect{closeRect.left - buttonWidth, bar.top, closeRect.left, bar.bottom}
	minRect := captionRect{maxRect.left - buttonWidth, bar.top, maxRect.left, bar.bottom}
	iconSize := physicalPixels(16, dpi)
	iconLeft := bar.left + physicalPixels(12, dpi)
	iconTop := bar.top + (height-iconSize)/2
	icon := captionRect{iconLeft, iconTop, iconLeft + iconSize, iconTop + iconSize}
	return captionGeometry{
		caption: bar, icon: icon,
		title:    captionRect{icon.right + physicalPixels(8, dpi), bar.top, minRect.left - physicalPixels(8, dpi), bar.bottom},
		minimize: minRect, maximize: maxRect, close: closeRect,
	}
}

func (g captionGeometry) hit(p captionPoint) int32 {
	for _, button := range []struct {
		rect captionRect
		hit  int32
	}{{g.close, hitClose}, {g.maximize, hitMaximize}, {g.minimize, hitMinimize}, {g.icon, hitSystemMenu}} {
		if button.rect.contains(p) {
			return button.hit
		}
	}
	if g.caption.contains(p) {
		return hitCaption
	}
	return 0
}
