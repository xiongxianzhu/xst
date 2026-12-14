#pragma once

// Coordinates are local to the destination, measured from its top left in
// logical units. The nearest outer quarter docks, the centre exchanges slots.
typedef enum { PaneSwap, PaneLeft, PaneRight, PaneTop, PaneBottom } PaneDrop;
enum { PanePreviewMs = 120, PaneLiftMs = 150 };
#define XST_PANE_LIFT_SCALE 0.92

// Compare displacement from the original press, not accumulated pointer jitter.
// AppKit reports points (scale 1), Win32 reports physical pixels (DPI / 96).
static inline int paneDragThresholdReached(double dx, double dy, double scale) {
    double threshold = 4.0 * scale;
    return dx * dx + dy * dy >= threshold * threshold;
}

static inline PaneDrop paneDropZone(double x, double y, double width, double height) {
    double dx = x < width / 2 ? x : width - x;
    double dy = y < height / 2 ? y : height - y;
    int horizontal = width >= 140 && dx < width / 4;
    int vertical = height >= 85 && dy < height / 4;
    if (horizontal && (!vertical || dx * height <= dy * width))
        return x < width / 2 ? PaneLeft : PaneRight;
    if (vertical)
        return y < height / 2 ? PaneTop : PaneBottom;
    return PaneSwap;
}
