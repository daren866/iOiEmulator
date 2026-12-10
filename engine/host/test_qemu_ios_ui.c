/* qemu_ios_ui ABI 的最小自测；不依赖 QEMU，可在 Linux 上直接跑。 */
#include "qemu_ios_ui.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

void qemu_ios_glue_pump_events(void);
void qemu_ios_glue_on_frame(const void *data, int width, int height);

extern unsigned test_user_event_key_code;
extern unsigned test_user_event_key_down;
extern int      test_user_event_mouse_x;
extern int      test_user_event_mouse_y;
extern unsigned test_user_event_mouse_buttons;
extern int      test_user_event_mouse_calls;

int main(void) {
    int w = -1, h = -1;
    qemu_ios_ui_frame_size(&w, &h);
    assert(w == 0 && h == 0);

    unsigned char frame[4 * 2 * 4];
    memset(frame, 0x7f, sizeof(frame));
    qemu_ios_ui_push_frame(frame, 4, 2);

    qemu_ios_ui_frame_size(&w, &h);
    assert(w == 4 && h == 2);

    const void *pixels = NULL;
    uint64_t serial = 0;
    assert(qemu_ios_ui_frame(&pixels, &w, &h, &serial));
    assert(pixels && w == 4 && h == 2 && serial == 1);
    assert(((const unsigned char *)pixels)[0] == 0x7f);

    /* serial 没变，不应该重复送帧 */
    assert(!qemu_ios_ui_frame(&pixels, &w, &h, &serial));
    qemu_ios_ui_push_frame(frame, 4, 2);
    assert(qemu_ios_ui_frame(&pixels, &w, &h, &serial));
    assert(serial == 2);

    /* 按键：KEY_BACK=158，应产出 EV_KEY + EV_SYN */
    qemu_ios_ui_cancel_input();
    qemu_ios_ui_key(158, true);
    qemu_ios_ui_event ev;
    assert(qemu_ios_ui_dequeue_event(&ev));
    assert(ev.type == QEMU_IOS_EV_KEY && ev.code == 158 && ev.value == 1);
    assert(qemu_ios_ui_dequeue_event(&ev));
    assert(ev.type == QEMU_IOS_EV_SYN);
    assert(!qemu_ios_ui_dequeue_event(&ev));

    /* 触摸：归一化坐标换算成像素坐标 */
    qemu_ios_ui_touch(0, QEMU_IOS_TOUCH_BEGIN, 0.5, 0.5);
    assert(qemu_ios_ui_dequeue_event(&ev));
    assert(ev.type == QEMU_IOS_EV_ABS && ev.code == 0x00 && ev.value == 2);
    assert(qemu_ios_ui_dequeue_event(&ev));
    assert(ev.type == QEMU_IOS_EV_ABS && ev.code == 0x01 && ev.value == 1);
    assert(qemu_ios_ui_dequeue_event(&ev));
    assert(ev.type == QEMU_IOS_EV_BTN && ev.code == 0x14a && ev.value == 1);
    assert(qemu_ios_ui_dequeue_event(&ev));
    assert(ev.type == QEMU_IOS_EV_SYN);

    /* 快照请求是单次消费 */
    qemu_ios_snapshot_save2("/tmp/save.img");
    char path[256];
    assert(qemu_ios_ui_take_snapshot_request(path, sizeof(path)));
    assert(strcmp(path, "/tmp/save.img") == 0);
    assert(!qemu_ios_ui_take_snapshot_request(path, sizeof(path)));

    qemu_ios_ui_set_ready(true);
    assert(qemu_ios_ui_ready());
    qemu_ios_vm_stopped();
    assert(!qemu_ios_ui_ready());

    /* glue：队列中的按键必须被翻译成 user_event_key(158, 1) */
    qemu_ios_ui_cancel_input();
    qemu_ios_ui_key(158, true);
    qemu_ios_glue_pump_events();
    assert(test_user_event_key_code == 158 && test_user_event_key_down == 1);

    /* glue：触摸只在 SYN_REPORT 时注入一次，坐标为像素坐标 */
    qemu_ios_ui_cancel_input();
    int calls_before = test_user_event_mouse_calls;
    qemu_ios_ui_touch(0, QEMU_IOS_TOUCH_BEGIN, 0.5, 0.5);
    qemu_ios_glue_pump_events();
    assert(test_user_event_mouse_calls == calls_before + 1);
    assert(test_user_event_mouse_x == 2 && test_user_event_mouse_y == 1);
    assert(test_user_event_mouse_buttons == 1);

    qemu_ios_glue_on_frame(frame, 4, 2);
    assert(qemu_ios_ui_ready());

    puts("qemu_ios_ui ABI self-test: OK");
    return 0;
}
