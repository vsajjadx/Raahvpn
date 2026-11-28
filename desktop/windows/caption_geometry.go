package main

// All visible window controls are drawn in the web UI. Keep WS_THICKFRAME
// and other unrelated style flags for native resizing and placement.
const nativeCaptionStyles uint32 = 0x00C00000 | 0x00080000 | 0x00020000 | 0x00010000

func customCaptionStyle(style uint32) uint32 {
	return style &^ nativeCaptionStyles
}

type captionRect struct{ left, top, right, bottom int32 }
type captionPoint struct{ x, y int32 }

func physicalPixels(logical int, dpi uint32) int32 {
	return int32((int64(logical)*int64(dpi) + 48) / 96)
}

func clientResizeHit(bounds captionRect, x, y, edge int32) int32 {
	if x < bounds.left || x >= bounds.right || y < bounds.top || y >= bounds.bottom {
		return 0
	}
	left, right := x-bounds.left < edge, bounds.right-x <= edge
	top, bottom := y-bounds.top < edge, bounds.bottom-y <= edge
	switch {
	case top && left:
		return 13 // HTTOPLEFT
	case top && right:
		return 14 // HTTOPRIGHT
	case bottom && left:
		return 16 // HTBOTTOMLEFT
	case bottom && right:
		return 17 // HTBOTTOMRIGHT
	case top:
		return 12 // HTTOP
	case bottom:
		return 15 // HTBOTTOM
	case left:
		return 10 // HTLEFT
	case right:
		return 11 // HTRIGHT
	default:
		return 0
	}
}
