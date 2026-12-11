/*
 * qemu_ios_ui.c — libqemu-ios-host 的实现。
 *
 * 不依赖 QEMU 头文件，所以可以在 Linux 上用 clang 直接编译、跑单元测试，
 * 也可以用 iOS SDK 编译成 arm64 静态库后再与 QEMU 目标文件合并。
 */
#include "qemu_ios_ui.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define EVENT_QUEUE_CAPACITY 256
#define SNAPSHOT_PATH_CAPACITY 1024
#define MAX_FRAME_BYTES (4096u * 4096u * 4u)

/* 帧缓冲：front 是 QEMU 刚提交的，read 是给 Swift 读的稳定副本。 */
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t *g_front = NULL;
static uint8_t *g_read = NULL;
static size_t   g_frame_capacity = 0;
static int      g_width = 0;
static int      g_height = 0;
static uint64_t g_serial = 0;

static qemu_ios_ui_event g_events[EVENT_QUEUE_CAPACITY];
static unsigned g_event_head = 0;
static unsigned g_event_tail = 0;
static uint64_t g_event_seq = 0;

static bool g_ready = false;
static bool g_paused = false;
static bool g_vm_started = false;
static bool g_foreground = false;

static char  g_snapshot_path[SNAPSHOT_PATH_CAPACITY];
static bool  g_snapshot_requested = false;
static bool  g_resume_requested = false;

static void ensure_frame_capacity(size_t bytes) {
    if (bytes == 0 || bytes <= g_frame_capacity) return;
    free(g_front);
    free(g_read);
    g_front = (uint8_t *)calloc(1, bytes);
    g_read  = (uint8_t *)calloc(1, bytes);
    g_frame_capacity = (g_front && g_read) ? bytes : 0;
}

static bool enqueue(uint16_t type, uint16_t code, int32_t value, uint32_t slot) {
    unsigned next = (g_event_tail + 1u) % EVENT_QUEUE_CAPACITY;
    if (next == g_event_head) return false; /* 队列满：丢弃，绝不阻塞 UI 线程 */
    qemu_ios_ui_event *e = &g_events[g_event_tail];
    e->type  = type;
    e->code  = code;
    e->value = value;
    e->slot  = slot;
    e->seq   = ++g_event_seq;
    g_event_tail = next;
    return true;
}

/* ---- Swift -> 宿主 ---------------------------------------------------- */

bool qemu_ios_ui_frame(const void **pixels, int *width, int *height,
                       uint64_t *serial) {
    pthread_mutex_lock(&g_lock);
    if (pixels) *pixels = NULL;
    if (width) *width = g_width;
    if (height) *height = g_height;
    if (!serial || !pixels || !g_read || *serial == g_serial) {
        pthread_mutex_unlock(&g_lock);
        return false;
    }
    memcpy(g_read, g_front, (size_t)g_width * (size_t)g_height * 4u);
    *pixels = g_read;
    *serial = g_serial;
    pthread_mutex_unlock(&g_lock);
    return true;
}

void qemu_ios_ui_frame_size(int *width, int *height) {
    pthread_mutex_lock(&g_lock);
    if (width) *width = g_width;
    if (height) *height = g_height;
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_ui_touch(uint32_t slot, int phase, double nx, double ny) {
    pthread_mutex_lock(&g_lock);
    int x = (int)(nx * (double)g_width);
    int y = (int)(ny * (double)g_height);
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x >= g_width) x = g_width - 1;
    if (y >= g_height) y = g_height - 1;

    /* 与 evdev 的顺序一致：ABS_X / ABS_Y / BTN_TOUCH / SYN_REPORT。
     * glue 只在 SYN_REPORT 时调用一次 user_event_mouse，避免重复注入。 */
    if (phase == QEMU_IOS_TOUCH_BEGIN || phase == QEMU_IOS_TOUCH_UPDATE) {
        enqueue(QEMU_IOS_EV_ABS, 0x00, x, slot);   /* ABS_X */
        enqueue(QEMU_IOS_EV_ABS, 0x01, y, slot);   /* ABS_Y */
        enqueue(QEMU_IOS_EV_BTN, 0x14a, 1, slot);  /* BTN_TOUCH 按下 */
    } else {
        enqueue(QEMU_IOS_EV_BTN, 0x14a, 0, slot);  /* BTN_TOUCH 抬起 */
    }
    enqueue(QEMU_IOS_EV_SYN, 0x00, 0, slot);       /* SYN_REPORT */
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_ui_button(int button, bool down) {
    pthread_mutex_lock(&g_lock);
    uint16_t code = (uint16_t)(0x110 + (button < 0 ? 0 : button)); /* BTN_LEFT */
    enqueue(QEMU_IOS_EV_BTN, code, down ? 1 : 0, 0);
    enqueue(QEMU_IOS_EV_SYN, 0, 0, 0);
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_ui_key(int linux_key_code, bool down) {
    pthread_mutex_lock(&g_lock);
    enqueue(QEMU_IOS_EV_KEY, (uint16_t)linux_key_code, down ? 1 : 0, 0);
    enqueue(QEMU_IOS_EV_SYN, 0, 0, 0);
    pthread_mutex_unlock(&g_lock);
}

bool qemu_ios_ui_ready(void) {
    pthread_mutex_lock(&g_lock);
    bool v = g_ready;
    pthread_mutex_unlock(&g_lock);
    return v;
}

bool qemu_ios_ui_paused(void) {
    pthread_mutex_lock(&g_lock);
    bool v = g_paused;
    pthread_mutex_unlock(&g_lock);
    return v;
}

void qemu_ios_vm_started(void) {
    pthread_mutex_lock(&g_lock);
    g_vm_started = true;
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_vm_stopped(void) {
    pthread_mutex_lock(&g_lock);
    g_vm_started = false;
    g_ready = false;
    pthread_mutex_unlock(&g_lock);
}

/* Swift 侧（EngineLinked/QemuEngineBridge.swift）用的是带 ui_ 前缀的名字：
 *
 *     @_silgen_name("qemu_ios_ui_vm_started")
 *     @_silgen_name("qemu_ios_ui_vm_stopped")
 *
 * 而 C 侧历史命名没有 ui_。两边都是「已发布的 ABI」，谁也不该单方面改，
 * 所以这里补一层别名，让两种写法都能链上。
 */
void qemu_ios_ui_vm_started(void) { qemu_ios_vm_started(); }
void qemu_ios_ui_vm_stopped(void) { qemu_ios_vm_stopped(); }

void qemu_ios_set_foreground(bool foreground) {
    pthread_mutex_lock(&g_lock);
    g_foreground = foreground;
    if (!foreground) g_event_head = g_event_tail; /* 丢弃未消费输入 */
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_ui_cancel_input(void) {
    pthread_mutex_lock(&g_lock);
    g_event_head = g_event_tail;
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_snapshot_save2(const char *path) {
    pthread_mutex_lock(&g_lock);
    if (path) {
        size_t n = strlen(path);
        if (n >= SNAPSHOT_PATH_CAPACITY) n = SNAPSHOT_PATH_CAPACITY - 1;
        memcpy(g_snapshot_path, path, n);
        g_snapshot_path[n] = '\0';
        g_snapshot_requested = true;
    }
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_snapshot_resume(void) {
    pthread_mutex_lock(&g_lock);
    g_resume_requested = true;
    pthread_mutex_unlock(&g_lock);
}

/* ---- QEMU glue -> 宿主 ------------------------------------------------ */

void qemu_ios_ui_push_frame(const void *bgra, int width, int height) {
    if (!bgra || width <= 0 || height <= 0) return;
    size_t bytes = (size_t)width * (size_t)height * 4u;
    if (bytes > MAX_FRAME_BYTES) return;

    pthread_mutex_lock(&g_lock);
    ensure_frame_capacity(bytes);
    if (g_frame_capacity >= bytes) {
        memcpy(g_front, bgra, bytes);
        g_width = width;
        g_height = height;
        ++g_serial;
    }
    pthread_mutex_unlock(&g_lock);
}

bool qemu_ios_ui_dequeue_event(qemu_ios_ui_event *out) {
    if (!out) return false;
    pthread_mutex_lock(&g_lock);
    if (g_event_head == g_event_tail) {
        pthread_mutex_unlock(&g_lock);
        return false;
    }
    *out = g_events[g_event_head];
    g_event_head = (g_event_head + 1u) % EVENT_QUEUE_CAPACITY;
    pthread_mutex_unlock(&g_lock);
    return true;
}

void qemu_ios_ui_set_ready(bool ready) {
    pthread_mutex_lock(&g_lock);
    g_ready = ready;
    pthread_mutex_unlock(&g_lock);
}

void qemu_ios_ui_set_paused(bool paused) {
    pthread_mutex_lock(&g_lock);
    g_paused = paused;
    pthread_mutex_unlock(&g_lock);
}

bool qemu_ios_ui_take_snapshot_request(char *out_path, size_t out_size) {
    pthread_mutex_lock(&g_lock);
    bool v = g_snapshot_requested;
    if (v && out_path && out_size) {
        size_t n = strlen(g_snapshot_path);
        if (n >= out_size) n = out_size - 1;
        memcpy(out_path, g_snapshot_path, n);
        out_path[n] = '\0';
    }
    g_snapshot_requested = false;
    pthread_mutex_unlock(&g_lock);
    return v;
}

bool qemu_ios_ui_take_resume_request(void) {
    pthread_mutex_lock(&g_lock);
    bool v = g_resume_requested;
    g_resume_requested = false;
    pthread_mutex_unlock(&g_lock);
    return v;
}
