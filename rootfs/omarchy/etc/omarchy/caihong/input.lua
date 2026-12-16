-- SPDX-License-Identifier: GPL-2.0-only
-- OnePlus Pad Pro / Pad 2 (caihong) Pogo keyboard, touchpad, touch & pen defaults.
hl.config({
    input = {
        kb_layout    = "us",
        follow_mouse = 1,
        touchpad = {
            natural_scroll       = true,
            tap_to_click         = true,
            disable_while_typing = true,
        },
        touchdevice = {
            output = "DSI-1",
        },
        tablet = {
            output = "DSI-1",
        },
    },
})
