/*
 * qemu_ios_glue.c — QEMU 侧的薄适配层。
 *
 * 只依赖三个稳定的 AOSP QEMU1 输入符号（声明见 qemu 源码根的 user-events.h）：
 *   user_event_key(code, down)             -> kbd_put_keycode -> goldfish_events
 *   user_event_mouse(dx, dy, dz, buttons)  -> kbd_mouse_event  -> goldfish_events
 *   user_event_generic(type, code, value)  -> goldfish_events 的 generic 通道
 *
 * 显示侧刻意不 include QEMU 的 console.h（那会拖进 config-host.h 等生成头），
 * 而是暴露 qemu_ios_glue_on_frame()，由 QEMU 里的 4 行 DisplayUpdateListener
 * 回调转接。具体改动写在 engine/host/README.md。
 *
 * 因此本文件可以脱离 QEMU 源码独立编译、单测，再以目标文件形式并入 libqemu-arm.a。
 */
#include "qemu_ios_ui.h"

#include <stdbool.h>
#include <stdint.h>

/* AOSP QEMU1: user-events.h */
extern void user_event_key(unsigned key, unsigned down);
extern void user_event_mouse(int dx, int dy, int dz, unsigned buttons_state);
extern void user_event_generic(int type, int code, int value);

#define ABS_X 0x00
#define ABS_Y 0x01
#define BTN_TOUCH 0x14a

/* 触摸状态：ABS / BTN 只更新状态，SYN_REPORT 时才注入一次。 */
static int  g_touch_x = 0;
static int  g_touch_y = 0;
static unsigned g_buttons = 0;

static void dispatch(const qemu_ios_ui_event *e) {
    switch (e->type) {
    case QEMU_IOS_EV_KEY:
        user_event_key((unsigned)e->code, e->value ? 1u : 0u);
        break;
    case QEMU_IOS_EV_ABS:
        if (e->code == ABS_X) g_touch_x = e->value;
        else if (e->code == ABS_Y) g_touch_y = e->value;
        break;
    case QEMU_IOS_EV_BTN:
        if (e->code == BTN_TOUCH) {
            g_buttons = e->value ? 1u : 0u; /* BTN_TOUCH -> buttons_state bit0 */
        } else {
            /* 鼠标左右键：0x110=BTN_LEFT, 0x111=BTN_RIGHT */
            g_buttons |= (e->value && e->code == 0x110) ? 1u : 0u;
        }
        break;
    case QEMU_IOS_EV_SYN:
        user_event_mouse(g_touch_x, g_touch_y, 0, g_buttons);
        break;
    default:
        user_event_generic(e->type, e->code, e->value);
        break;
    }
}

/* 由 QEMU 主循环定期调用（建议挂到 qemu_run_timers /gui timer 上）。 */
void qemu_ios_glue_pump_events(void) {
    qemu_ios_ui_event ev;
    while (qemu_ios_ui_dequeue_event(&ev)) {
        dispatch(&ev);
    }
}

/* 由 QEMU 的 DisplayUpdateListener 回调调用；surface 是 32bpp BGRX，
 * 与 ABI 约定的 BGRA 逐字节一致（第 4 字节 QEMU 不用，Swift 直接忽略）。
 */
void qemu_ios_glue_on_frame(const void *data, int width, int height) {
    qemu_ios_ui_push_frame(data, width, height);
    qemu_ios_ui_set_ready(true);
}
