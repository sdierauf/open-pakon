#ifndef PAKON_IOKIT_H
#define PAKON_IOKIT_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct pakon_usb_dev_info {
    uint16_t vid;
    uint16_t pid;
    uint32_t location_id;
    uint8_t address;
    uint8_t dev_class;
    uint16_t bcd_device;
} pakon_usb_dev_info_t;

typedef enum pakon_usb_status {
    PAKON_USB_OK = 0,
    PAKON_USB_NO_DEVICE = -1,
    PAKON_USB_TIMEOUT = -2,
    PAKON_USB_STALL = -3,
    PAKON_USB_REFUSED = -4,
    PAKON_USB_DISCONNECTED = -5,
    PAKON_USB_CANCELLED = -6,
    PAKON_USB_ERROR = -7,
} pakon_usb_status_t;

typedef struct pakon_usb_handle pakon_usb_handle_t;
typedef struct pakon_usb_monitor pakon_usb_monitor_t;

typedef void (*pakon_async_read_cb)(void *ctx, int32_t status, uint32_t actual_len, void *buf_ctx);
typedef void (*pakon_hotplug_cb)(void *ctx);

/// Create an IOKit matching dictionary for `kIOUSBDeviceClassName` with `idVendor`
/// (and optional `idProduct`) nested under `kIOPropertyMatchKey`.
/// Caller owns the returned reference (`CFRelease` or pass to a consuming IOKit API).
CFMutableDictionaryRef pakon_usb_create_match_dict(uint16_t vid, bool filter_pid, uint16_t pid) CF_RETURNS_RETAINED;

/// Enumerate all USB devices with Pakon VID (0x0F05). Returns count (>= 0) or negative on error.
int32_t pakon_usb_list(pakon_usb_dev_info_t *out_list, size_t max_count);

/// Open a Pakon USB device matching `vid` and `pid`.
/// If `claim_interface` is true, sets config 1 if needed, claims interface 0, alt 0, and resolves pipes.
pakon_usb_status_t pakon_usb_open(
    uint16_t vid,
    uint16_t pid,
    bool claim_interface,
    pakon_usb_handle_t **out_handle,
    pakon_usb_dev_info_t *out_info,
    char *err_buf,
    size_t err_len
);

void pakon_usb_close(pakon_usb_handle_t *h);
void pakon_usb_retain(pakon_usb_handle_t *h);
void pakon_usb_release(pakon_usb_handle_t *h);

bool pakon_usb_has_image_pipe(const pakon_usb_handle_t *h);
uint16_t pakon_usb_max_packet_size(const pakon_usb_handle_t *h, uint8_t ep);

/// EP0 control transfer. Refuses vendor request 0xA2 and reserved request type 3 in C.
pakon_usb_status_t pakon_usb_control(
    pakon_usb_handle_t *h,
    uint8_t request_type,
    uint8_t request,
    uint16_t value,
    uint16_t index,
    uint8_t *data,
    uint16_t length,
    uint32_t timeout_ms,
    uint32_t *out_actual_len,
    char *err_buf,
    size_t err_len
);

pakon_usb_status_t pakon_usb_bulk_write(
    pakon_usb_handle_t *h,
    uint8_t ep,
    const uint8_t *data,
    uint32_t length,
    uint32_t timeout_ms,
    uint32_t *out_actual_len,
    char *err_buf,
    size_t err_len
);

pakon_usb_status_t pakon_usb_bulk_read(
    pakon_usb_handle_t *h,
    uint8_t ep,
    uint8_t *data,
    uint32_t length,
    uint32_t timeout_ms,
    uint32_t *out_actual_len,
    char *err_buf,
    size_t err_len
);

/// Map a synchronous ReadPipeTO result to pakon_usb_status_t.
/// Per IOUSBLib.h, ReadPipeTO does not update `size` on error and the buffer
/// contains no valid data, so `*out_actual_len` is zeroed for any non-success result.
pakon_usb_status_t pakon_usb_resolve_bulk_read(
    int32_t iokit_ret,
    uint8_t ep,
    uint32_t reported_size,
    uint32_t *out_actual_len,
    char *err_buf,
    size_t err_len
);

pakon_usb_status_t pakon_usb_clear_halt(pakon_usb_handle_t *h, uint8_t ep);
pakon_usb_status_t pakon_usb_abort_pipe(pakon_usb_handle_t *h, uint8_t ep);

/// Start dedicated CFRunLoop thread + async event source for ReadPipeAsyncTO.
pakon_usb_status_t pakon_usb_async_start(pakon_usb_handle_t *h, char *err_buf, size_t err_len);
void pakon_usb_async_stop(pakon_usb_handle_t *h);

pakon_usb_status_t pakon_usb_async_read(
    pakon_usb_handle_t *h,
    uint8_t ep,
    uint8_t *buf,
    uint32_t length,
    uint32_t timeout_ms,
    pakon_async_read_cb cb,
    void *ctx,
    void *buf_ctx
);

/// Start IOKit attach/detach notification monitor for VID 0x0F05.
pakon_usb_monitor_t *pakon_usb_monitor_start(pakon_hotplug_cb cb, void *ctx);
void pakon_usb_monitor_stop(pakon_usb_monitor_t *mon);

#ifdef __cplusplus
}
#endif

#endif /* PAKON_IOKIT_H */
