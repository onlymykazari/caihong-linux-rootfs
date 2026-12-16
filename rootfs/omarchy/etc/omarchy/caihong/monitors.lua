-- SPDX-License-Identifier: GPL-2.0-only
-- OnePlus Pad Pro / Pad 2 (caihong) display defaults for Omarchy (Hyprland 0.57+ Lua).
-- The native DSI-1 panel is 3000x2120; 60/72/96/120 Hz switch seamlessly while
-- 144 Hz requires a black-screen modeset, so default to 120 Hz at 2x scale.
hl.monitor({
    output   = "DSI-1",
    mode     = "3000x2120@120",
    position = "0x0",
    scale    = 2,
})

-- Allow external DisplayPort Alt-Mode monitors to attach automatically.
hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = "auto",
})
