/*
 * qemu_ios_ui.h — iOiEmulator 宿主 / QEMU 之间的 C ABI。
 *
 * 这一层刻意不依赖任何 QEMU 头文件：Swift 通过 @_silgen_name 直接调用，
 * QEMU 侧的 glue 通过 qemu_ios_ui_push_frame() / qemu_ios_ui_dequeue_event()
 * 取帧和取事件。这样宿主 ABI 可以先于 QEMU 移植完成、独立编译与测试。
 *
 * 线程约定：
 *   - UI 线程：qemu_ios_ui_frame() / qemu_ios_ui_touch() / qemu_ios_ui_key()
 *   - QEMU vCPU 线程：qemu_ios_ui_push_frame() / qemu_ios_ui_dequeue_*()
 * 全部函数内部加锁，均可跨线程调用。
 */
#ifndef QEMU_IOS_UI_H
#define QEMU_IOS_UI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__GNUC__) || defined(__clang__)
#define QEMU_IOS_UI_EXPORT __attribute__((visibility("default")))
#else
#define QEMU_IOS_UI_EXPORT
#endif

#define QEMU_IOS_TOUCH_BEGIN  0
#define QEMU_IOS_TOUCH_UPDATE 1
#define QEMU_IOS_TOUCH_END    2
#define QEMU_IOS_TOUCH_CANCEL 3

/** 事件类型：与 Linux input event 对齐，方便直接喂给 goldfish_events。 */
#define QEMU_IOS_EV_SYN  0
#define QEMU_IOS_EV_KEY  1
#define QEMU_IOS_EV_ABS  2
#define QEMU_IOS_EV_BTN  3

typedef struct qemu_ios_ui_event {
    uint16_t type;   /* QEMU_IOS_EV_* */
    uint16_t code;   /* evdev keycode / ABS_X / ABS_Y / BTN_* */
    int32_t  value;  /* 1 按下 / 0 抬起；ABS 为像素坐标 */
    uint32_t slot;   /* 多点触摸槽位，键盘恒为 0 */
    uint64_t seq;    /* 单调递增，调试用 */
} qemu_ios_ui_event;

/* ---- Swift -> 宿主 ---------------------------------------------------- */

/** 取最新一帧。pixels 为紧密打包的 BGRA8888，返回 false 表示无新帧。 */
QEMU_IOS_UI_EXPORT bool qemu_ios_ui_frame(const void **pixels,
                                          int *width, int *height,
                                          uint64_t *serial);

/** 当前帧缓冲尺寸（可能返回 0,0，表示还没有帧）。 */
QEMU_IOS_UI_EXPORT void qemu_ios_ui_frame_size(int *width, int *height);

/** 归一化坐标 [0,1] 的触摸事件，phase 为 QEMU_IOS_TOUCH_*。 */
QEMU_IOS_UI_EXPORT void qemu_ios_ui_touch(uint32_t slot, int phase,
                                          double nx, double ny);

/** 鼠标/按键 0=左键 1=右键 2=中键。 */
QEMU_IOS_UI_EXPORT void qemu_ios_ui_button(int button, bool down);

/** Linux evdev keycode（KEY_BACK=158 等），悬浮窗六键走这里。 */
QEMU_IOS_UI_EXPORT void qemu_ios_ui_key(int linux_key_code, bool down);

QEMU_IOS_UI_EXPORT bool qemu_ios_ui_ready(void);
QEMU_IOS_UI_EXPORT bool qemu_ios_ui_paused(void);

QEMU_IOS_UI_EXPORT void qemu_ios_vm_started(void);
QEMU_IOS_UI_EXPORT void qemu_ios_vm_stopped(void);
QEMU_IOS_UI_EXPORT void qemu_ios_set_foreground(bool foreground);

/** 丢弃队列中尚未送到 guest 的输入（切后台 / 暂停时调用）。 */
QEMU_IOS_UI_EXPORT void qemu_ios_ui_cancel_input(void);

QEMU_IOS_UI_EXPORT void qemu_ios_snapshot_save2(const char *path);
QEMU_IOS_UI_EXPORT void qemu_ios_snapshot_resume(void);

/* ---- QEMU glue -> 宿主 ------------------------------------------------ */

/** 引擎侧提交一帧 BGRA8888；内部复制到后台缓冲并递增 serial。 */
QEMU_IOS_UI_EXPORT void qemu_ios_ui_push_frame(const void *bgra,
                                               int width, int height);

/** 引擎侧取出一个待注入事件；返回 false 表示队列空。 */
QEMU_IOS_UI_EXPORT bool qemu_ios_ui_dequeue_event(qemu_ios_ui_event *out);

/** 引擎侧报告状态。 */
QEMU_IOS_UI_EXPORT void qemu_ios_ui_set_ready(bool ready);
QEMU_IOS_UI_EXPORT void qemu_ios_ui_set_paused(bool paused);

/** 快照：引擎侧查询待处理请求。返回 false 表示无请求。 */
QEMU_IOS_UI_EXPORT bool qemu_ios_ui_take_snapshot_request(char *out_path,
                                                          size_t out_size);
QEMU_IOS_UI_EXPORT bool qemu_ios_ui_take_resume_request(void);

#ifdef __cplusplus
}
#endif

#endif /* QEMU_IOS_UI_H */
