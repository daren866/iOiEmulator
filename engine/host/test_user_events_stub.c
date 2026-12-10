/* 测试替身：代替 AOSP QEMU1 的 user-events-qemu.c，并记录调用参数。 */
#include <stdbool.h>
#include <stdint.h>

unsigned  test_user_event_key_code = 0;
unsigned  test_user_event_key_down = 0;
int       test_user_event_mouse_x = 0;
int       test_user_event_mouse_y = 0;
unsigned  test_user_event_mouse_buttons = 0;
int       test_user_event_mouse_calls = 0;

void user_event_key(unsigned key, unsigned down) {
    test_user_event_key_code = key;
    test_user_event_key_down = down;
}

void user_event_mouse(int dx, int dy, int dz, unsigned buttons_state) {
    (void)dz;
    test_user_event_mouse_x = dx;
    test_user_event_mouse_y = dy;
    test_user_event_mouse_buttons = buttons_state;
    ++test_user_event_mouse_calls;
}

void user_event_generic(int type, int code, int value) {
    (void)type; (void)code; (void)value;
}
