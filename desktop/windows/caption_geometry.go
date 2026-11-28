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
