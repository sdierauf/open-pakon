#include "pakon_iokit.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitKeys.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define PAKON_VID 0x0F05

struct pakon_usb_handle {
    IOUSBDeviceInterface650 **dev;
    IOUSBInterfaceInterface650 **intf;
    bool dev_open;
    bool intf_open;

    uint8_t pipe_cmd_out;
    uint16_t mps_cmd_out;
    uint8_t pipe_cmd_in;
    uint16_t mps_cmd_in;
    uint8_t pipe_img_in;
    uint16_t mps_img_in;

    // Async event loop state
    pthread_t async_thread;
    bool async_starting;
    bool async_running;
    bool async_stopping;
    pthread_mutex_t async_mu;
    pthread_cond_t async_cv;
    CFRunLoopRef async_rl;
    CFRunLoopSourceRef async_src;
    bool async_ready;
    bool async_stop_requested;
    IOReturn async_init_ret;
    size_t async_inflight;
    int refcount;
};

static void handle_release(pakon_usb_handle_t *h) {
    if (!h) return;
    pthread_mutex_lock(&h->async_mu);
    int remaining = --h->refcount;
    pthread_mutex_unlock(&h->async_mu);
    if (remaining > 0) return;

    if (h->intf) {
        if (h->intf_open) {
            (*h->intf)->USBInterfaceClose(h->intf);
            h->intf_open = false;
        }
        (*h->intf)->Release(h->intf);
        h->intf = NULL;
    }
    if (h->dev) {
        if (h->dev_open) {
            (*h->dev)->USBDeviceClose(h->dev);
            h->dev_open = false;
        }
        (*h->dev)->Release(h->dev);
        h->dev = NULL;
    }
    pthread_mutex_destroy(&h->async_mu);
    pthread_cond_destroy(&h->async_cv);
    free(h);
}

void pakon_usb_retain(pakon_usb_handle_t *h) {
    if (!h) return;
    pthread_mutex_lock(&h->async_mu);
    if (h->refcount > 0) {
        h->refcount++;
    }
    pthread_mutex_unlock(&h->async_mu);
}

void pakon_usb_release(pakon_usb_handle_t *h) {
    handle_release(h);
}

typedef struct pakon_async_req {
    pakon_usb_handle_t *h;
    pakon_async_read_cb cb;
    void *ctx;
    void *buf_ctx;
} pakon_async_req_t;

static void set_err(char *buf, size_t len, const char *fmt, ...) {
    if (!buf || len == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, len, fmt, ap);
    va_end(ap);
}

static pakon_usb_status_t map_ioreturn(IOReturn kr) {
    if (kr == kIOReturnSuccess) return PAKON_USB_OK;
    if (kr == kIOUSBTransactionTimeout || kr == kIOReturnTimeout) return PAKON_USB_TIMEOUT;
    if (kr == kIOUSBPipeStalled) return PAKON_USB_STALL;
    if (kr == kIOReturnAborted) return PAKON_USB_CANCELLED;
    if (kr == kIOReturnNoDevice ||
        kr == kIOReturnNotResponding ||
        kr == kIOReturnNotAttached ||
        kr == kIOReturnOffline ||
        kr == kIOReturnNotReady ||
        kr == kIOReturnNotOpen) {
        return PAKON_USB_DISCONNECTED;
    }
    return PAKON_USB_ERROR;
}

static IOUSBDeviceInterface650 **query_device_interface(io_service_t service) {
    IOCFPlugInInterface **plug = NULL;
    SInt32 score = 0;
    IOReturn kr = IOCreatePlugInInterfaceForService(
        service, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score);
    if (kr != kIOReturnSuccess || !plug) return NULL;
    IOUSBDeviceInterface650 **dev = NULL;
    HRESULT hr = (*plug)->QueryInterface(
        plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID650), (LPVOID *)&dev);
    (*plug)->Release(plug);
    if (hr != S_OK || !dev) return NULL;
    return dev;
}

static IOUSBInterfaceInterface650 **query_interface_interface(io_service_t service) {
    IOCFPlugInInterface **plug = NULL;
    SInt32 score = 0;
    IOReturn kr = IOCreatePlugInInterfaceForService(
        service, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score);
    if (kr != kIOReturnSuccess || !plug) return NULL;
    IOUSBInterfaceInterface650 **intf = NULL;
    HRESULT hr = (*plug)->QueryInterface(
        plug, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID650), (LPVOID *)&intf);
    (*plug)->Release(plug);
    if (hr != S_OK || !intf) return NULL;
    return intf;
}

static bool fill_dev_info(IOUSBDeviceInterface650 **dev, pakon_usb_dev_info_t *info) {
    memset(info, 0, sizeof(*info));
    if ((*dev)->GetDeviceVendor(dev, &info->vid) != kIOReturnSuccess) return false;
    if ((*dev)->GetDeviceProduct(dev, &info->pid) != kIOReturnSuccess) return false;
    (void)(*dev)->GetLocationID(dev, &info->location_id);
    USBDeviceAddress addr = 0;
    if ((*dev)->GetDeviceAddress(dev, &addr) == kIOReturnSuccess) {
        info->address = (uint8_t)(addr & 0xFF);
    }
    (void)(*dev)->GetDeviceClass(dev, &info->dev_class);
    (void)(*dev)->GetDeviceReleaseNumber(dev, &info->bcd_device);
    return true;
}

// On macOS, IOUSBHostDevice::matchPropertyTable() enforces USB Common Class
// matching rules when idVendor is placed at the top level of an
// IOServiceMatching(kIOUSBDeviceClassName) dictionary: top-level idVendor
// without idProduct is rejected and matches 0 devices. Nesting idVendor (and
// optional idProduct) under kIOPropertyMatchKey matches the IORegistry
// property table directly for both enumeration and hotplug notifications.
CFMutableDictionaryRef pakon_usb_create_match_dict(uint16_t vid, bool filter_pid, uint16_t pid) {
    CFMutableDictionaryRef match = IOServiceMatching(kIOUSBDeviceClassName);
    if (!match) return NULL;
    CFMutableDictionaryRef props = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!props) {
        CFRelease(match);
        return NULL;
    }
    int vid_int = (int)vid;
    CFNumberRef vid_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &vid_int);
    if (!vid_num) {
        CFRelease(props);
        CFRelease(match);
        return NULL;
    }
    CFDictionarySetValue(props, CFSTR(kUSBVendorID), vid_num);
    CFRelease(vid_num);

    if (filter_pid) {
        int pid_int = (int)pid;
        CFNumberRef pid_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pid_int);
        if (!pid_num) {
            CFRelease(props);
            CFRelease(match);
            return NULL;
        }
        CFDictionarySetValue(props, CFSTR(kUSBProductID), pid_num);
        CFRelease(pid_num);
    }

    CFDictionarySetValue(match, CFSTR(kIOPropertyMatchKey), props);
    CFRelease(props);
    return match;
}

int32_t pakon_usb_list(pakon_usb_dev_info_t *out_list, size_t max_count) {
    CFMutableDictionaryRef match = pakon_usb_create_match_dict(PAKON_VID, false, 0);
    if (!match) return -1;
    io_iterator_t iter = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter);
    if (kr != KERN_SUCCESS) return -1;
    if (iter == IO_OBJECT_NULL) return 0;

    int32_t found = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        IOUSBDeviceInterface650 **dev = query_device_interface(service);
        IOObjectRelease(service);
        if (!dev) continue;
        pakon_usb_dev_info_t info;
        if (fill_dev_info(dev, &info) && info.vid == PAKON_VID) {
            if (out_list && (size_t)found < max_count) {
                out_list[found] = info;
            }
            found++;
        }
        (*dev)->Release(dev);
    }
    IOObjectRelease(iter);
    return found;
}

static bool resolve_pipes(pakon_usb_handle_t *h, char *err_buf, size_t err_len) {
    UInt8 numEndpoints = 0;
    IOReturn kr = (*h->intf)->GetNumEndpoints(h->intf, &numEndpoints);
    if (kr != kIOReturnSuccess) {
        set_err(err_buf, err_len, "GetNumEndpoints failed: 0x%08x", kr);
        return false;
    }
    for (UInt8 pipeRef = 1; pipeRef <= numEndpoints; pipeRef++) {
        UInt8 dir = 0, num = 0, xferType = 0, interval = 0;
        UInt16 mps = 0;
        kr = (*h->intf)->GetPipeProperties(h->intf, pipeRef, &dir, &num, &xferType, &mps, &interval);
        if (kr != kIOReturnSuccess || xferType != kUSBBulk) continue;
        uint8_t ep = (uint8_t)(((dir == kUSBIn) ? 0x80 : 0x00) | (num & 0x0F));
        if (ep == 0x01) {
            h->pipe_cmd_out = pipeRef;
            h->mps_cmd_out = mps;
        } else if (ep == 0x81) {
            h->pipe_cmd_in = pipeRef;
            h->mps_cmd_in = mps;
        } else if (ep == 0x86) {
            h->pipe_img_in = pipeRef;
            h->mps_img_in = mps;
        }
    }
    if (h->pipe_cmd_out == 0 || h->pipe_cmd_in == 0) {
        set_err(err_buf, err_len, "missing bulk command pipes (0x01/0x81)");
        return false;
    }
    return true;
}

pakon_usb_status_t pakon_usb_open(
    uint16_t vid,
    uint16_t pid,
    bool claim_interface,
    pakon_usb_handle_t **out_handle,
    pakon_usb_dev_info_t *out_info,
    char *err_buf,
    size_t err_len
) {
    if (!out_handle) return PAKON_USB_ERROR;
    *out_handle = NULL;

    CFMutableDictionaryRef match = pakon_usb_create_match_dict(vid, true, pid);
    if (!match) {
        set_err(err_buf, err_len, "failed to create USB matching dictionary");
        return PAKON_USB_ERROR;
    }
    io_iterator_t iter = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter);
    if (kr != KERN_SUCCESS) {
        set_err(err_buf, err_len, "IOServiceGetMatchingServices failed: 0x%08x", kr);
        return PAKON_USB_ERROR;
    }
    if (iter == IO_OBJECT_NULL) {
        set_err(err_buf, err_len, "no Pakon scanner found (0x%04x:0x%04x)", vid, pid);
        return PAKON_USB_NO_DEVICE;
    }

    io_service_t service;
    IOUSBDeviceInterface650 **matched_dev = NULL;
    pakon_usb_dev_info_t matched_info;
    memset(&matched_info, 0, sizeof(matched_info));
    bool saw_candidate = false;
    IOReturn last_open_ret = kIOReturnSuccess;

    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        IOUSBDeviceInterface650 **dev = query_device_interface(service);
        IOObjectRelease(service);
        if (!dev) continue;
        pakon_usb_dev_info_t info;
        if (fill_dev_info(dev, &info) && info.vid == vid && info.pid == pid) {
            saw_candidate = true;
            IOReturn open_ret = (*dev)->USBDeviceOpen(dev);
            if (open_ret == kIOReturnSuccess) {
                matched_dev = dev;
                matched_info = info;
                break;
            }
            last_open_ret = open_ret;
            (*dev)->Release(dev);
            // If another process holds this node or a stale node is terminating during
            // re-enumeration, keep scanning for another matching candidate.
            if (open_ret == kIOReturnExclusiveAccess ||
                open_ret == kIOReturnNoDevice ||
                open_ret == kIOReturnNotAttached) {
                continue;
            }
            break;
        }
        (*dev)->Release(dev);
    }
    IOObjectRelease(iter);

    if (!matched_dev) {
        if (saw_candidate && last_open_ret != kIOReturnSuccess) {
            set_err(err_buf, err_len, "USBDeviceOpen failed: 0x%08x", last_open_ret);
            return map_ioreturn(last_open_ret);
        }
        set_err(err_buf, err_len, "no Pakon scanner found (0x%04x:0x%04x)", vid, pid);
        return PAKON_USB_NO_DEVICE;
    }

    pakon_usb_handle_t *h = (pakon_usb_handle_t *)calloc(1, sizeof(pakon_usb_handle_t));
    if (!h) {
        (*matched_dev)->USBDeviceClose(matched_dev);
        (*matched_dev)->Release(matched_dev);
        return PAKON_USB_ERROR;
    }
    pthread_mutex_init(&h->async_mu, NULL);
    pthread_cond_init(&h->async_cv, NULL);
    h->refcount = 1;
    h->dev = matched_dev;
    h->dev_open = true;
    IOReturn ret = kIOReturnSuccess;

    // Following libpakon PakonDevice.cpp: check active config and set config 1 if needed.
    // Tolerate failure on cold boot (claim_interface == false) since EP0 works unconfigured.
    UInt8 num_cfg = 0, active_cfg = 0;
    if ((*h->dev)->GetNumberOfConfigurations(h->dev, &num_cfg) == kIOReturnSuccess &&
        (*h->dev)->GetConfiguration(h->dev, &active_cfg) == kIOReturnSuccess &&
        active_cfg != 1 && num_cfg > 0) {
        IOReturn cfg_ret = (*h->dev)->SetConfiguration(h->dev, 1);
        if (cfg_ret != kIOReturnSuccess && claim_interface) {
            set_err(err_buf, err_len, "SetConfiguration(1) failed: 0x%08x", cfg_ret);
            pakon_usb_close(h);
            return map_ioreturn(cfg_ret);
        }
    }

    if (claim_interface) {
        IOUSBFindInterfaceRequest req;
        req.bInterfaceClass = kIOUSBFindInterfaceDontCare;
        req.bInterfaceSubClass = kIOUSBFindInterfaceDontCare;
        req.bInterfaceProtocol = kIOUSBFindInterfaceDontCare;
        req.bAlternateSetting = kIOUSBFindInterfaceDontCare;

        io_service_t intf_service = IO_OBJECT_NULL;
        for (int attempt = 0; attempt < 10; attempt++) {
            io_iterator_t intf_iter = IO_OBJECT_NULL;
            ret = (*h->dev)->CreateInterfaceIterator(h->dev, &req, &intf_iter);
            if (ret != kIOReturnSuccess) {
                set_err(err_buf, err_len, "CreateInterfaceIterator failed: 0x%08x", ret);
                pakon_usb_close(h);
                return map_ioreturn(ret);
            }
            intf_service = IOIteratorNext(intf_iter);
            IOObjectRelease(intf_iter);
            if (intf_service != IO_OBJECT_NULL) {
                break;
            }
            if (attempt < 9) {
                usleep(50000);
            }
        }
        if (intf_service == IO_OBJECT_NULL) {
            set_err(err_buf, err_len, "interface 0 not found");
            pakon_usb_close(h);
            return PAKON_USB_ERROR;
        }
        h->intf = query_interface_interface(intf_service);
        IOObjectRelease(intf_service);
        if (!h->intf) {
            set_err(err_buf, err_len, "failed to acquire IOUSBInterfaceInterface650");
            pakon_usb_close(h);
            return PAKON_USB_ERROR;
        }

        ret = (*h->intf)->USBInterfaceOpen(h->intf);
        if (ret != kIOReturnSuccess) {
            set_err(err_buf, err_len, "USBInterfaceOpen failed: 0x%08x", ret);
            pakon_usb_close(h);
            return map_ioreturn(ret);
        }
        h->intf_open = true;

        (void)(*h->intf)->SetAlternateInterface(h->intf, 0);
        if (!resolve_pipes(h, err_buf, err_len)) {
            pakon_usb_close(h);
            return PAKON_USB_ERROR;
        }
    }

    if (out_info) *out_info = matched_info;
    *out_handle = h;
    return PAKON_USB_OK;
}

void pakon_usb_close(pakon_usb_handle_t *h) {
    if (!h) return;
    pakon_usb_async_stop(h);
    handle_release(h);
}

bool pakon_usb_has_image_pipe(const pakon_usb_handle_t *h) {
    return h && h->pipe_img_in != 0;
}

uint16_t pakon_usb_max_packet_size(const pakon_usb_handle_t *h, uint8_t ep) {
    if (!h) return 0;
    if (ep == 0x01) return h->mps_cmd_out;
    if (ep == 0x81) return h->mps_cmd_in;
    if (ep == 0x86) return h->mps_img_in;
    return 0;
}

static uint8_t pipe_for_ep(const pakon_usb_handle_t *h, uint8_t ep) {
    if (!h) return 0;
    if (ep == 0x01) return h->pipe_cmd_out;
    if (ep == 0x81) return h->pipe_cmd_in;
    if (ep == 0x86) return h->pipe_img_in;
    return 0;
}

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
) {
    if (out_actual_len) *out_actual_len = 0;
    if (!h || !h->dev) return PAKON_USB_NO_DEVICE;
    uint8_t ty = (request_type >> 5) & 3;
    if (ty == 3) {
        set_err(err_buf, err_len, "refused reserved request type 0x%02x", request_type);
        return PAKON_USB_REFUSED;
    }
    if (ty == 2 && request == 0xA2) {
        set_err(err_buf, err_len, "refused vendor request 0xA2");
        return PAKON_USB_REFUSED;
    }

    IOUSBDevRequestTO req;
    memset(&req, 0, sizeof(req));
    req.bmRequestType = request_type;
    req.bRequest = request;
    req.wValue = value;
    req.wIndex = index;
    req.wLength = length;
    req.pData = data;
    req.noDataTimeout = timeout_ms;
    req.completionTimeout = timeout_ms;

    IOReturn ret = (*h->dev)->DeviceRequestTO(h->dev, &req);
    if (ret != kIOReturnSuccess) {
        set_err(err_buf, err_len, "DeviceRequestTO failed: 0x%08x", (uint32_t)ret);
        return map_ioreturn(ret);
    }
    if (out_actual_len) *out_actual_len = req.wLenDone;
    return PAKON_USB_OK;
}

pakon_usb_status_t pakon_usb_bulk_write(
    pakon_usb_handle_t *h,
    uint8_t ep,
    const uint8_t *data,
    uint32_t length,
    uint32_t timeout_ms,
    uint32_t *out_actual_len,
    char *err_buf,
    size_t err_len
) {
    if (out_actual_len) *out_actual_len = 0;
    if (!h || !h->intf) return PAKON_USB_NO_DEVICE;
    uint8_t pipe = pipe_for_ep(h, ep);
    if (pipe == 0) {
        set_err(err_buf, err_len, "no pipe for endpoint 0x%02x", ep);
        return PAKON_USB_ERROR;
    }
    IOReturn ret = (*h->intf)->WritePipeTO(h->intf, pipe, (void *)data, length, timeout_ms, timeout_ms);
    if (ret == kIOUSBPipeStalled) {
        (void)(*h->intf)->ClearPipeStallBothEnds(h->intf, pipe);
        set_err(err_buf, err_len, "endpoint 0x%02x stalled", ep);
        return PAKON_USB_STALL;
    }
    if (ret != kIOReturnSuccess) {
        set_err(err_buf, err_len, "WritePipeTO(0x%02x) failed: 0x%08x", ep, (uint32_t)ret);
        return map_ioreturn(ret);
    }
    if (out_actual_len) *out_actual_len = length;
    return PAKON_USB_OK;
}

pakon_usb_status_t pakon_usb_resolve_bulk_read(
    int32_t iokit_ret,
    uint8_t ep,
    uint32_t reported_size,
    uint32_t *out_actual_len,
    char *err_buf,
    size_t err_len
) {
    if (out_actual_len) *out_actual_len = 0;
    IOReturn ret = (IOReturn)iokit_ret;
    if (ret == kIOUSBPipeStalled) {
        set_err(err_buf, err_len, "endpoint 0x%02x stalled", ep);
        return PAKON_USB_STALL;
    }
    if (ret != kIOReturnSuccess) {
        set_err(err_buf, err_len, "ReadPipeTO(0x%02x) failed: 0x%08x", ep, (uint32_t)ret);
        return map_ioreturn(ret);
    }
    if (err_buf && err_len > 0) err_buf[0] = '\0';
    if (out_actual_len) *out_actual_len = reported_size;
    return PAKON_USB_OK;
}

pakon_usb_status_t pakon_usb_bulk_read(
    pakon_usb_handle_t *h,
    uint8_t ep,
    uint8_t *data,
    uint32_t length,
    uint32_t timeout_ms,
    uint32_t *out_actual_len,
    char *err_buf,
    size_t err_len
) {
    if (out_actual_len) *out_actual_len = 0;
    if (!h || !h->intf) return PAKON_USB_NO_DEVICE;
    uint8_t pipe = pipe_for_ep(h, ep);
    if (pipe == 0) {
        set_err(err_buf, err_len, "no pipe for endpoint 0x%02x", ep);
        return PAKON_USB_ERROR;
    }
    UInt32 size = length;
    IOReturn ret = (*h->intf)->ReadPipeTO(h->intf, pipe, data, &size, timeout_ms, timeout_ms);
    if (ret == kIOUSBPipeStalled) {
        (void)(*h->intf)->ClearPipeStallBothEnds(h->intf, pipe);
    }
    return pakon_usb_resolve_bulk_read((int32_t)ret, ep, size, out_actual_len, err_buf, err_len);
}

pakon_usb_status_t pakon_usb_clear_halt(pakon_usb_handle_t *h, uint8_t ep) {
    if (!h || !h->intf) return PAKON_USB_NO_DEVICE;
    uint8_t pipe = pipe_for_ep(h, ep);
    if (pipe == 0) return PAKON_USB_ERROR;
    return map_ioreturn((*h->intf)->ClearPipeStallBothEnds(h->intf, pipe));
}

pakon_usb_status_t pakon_usb_abort_pipe(pakon_usb_handle_t *h, uint8_t ep) {
    if (!h || !h->intf) return PAKON_USB_NO_DEVICE;
    uint8_t pipe = pipe_for_ep(h, ep);
    if (pipe == 0) return PAKON_USB_ERROR;
    return map_ioreturn((*h->intf)->AbortPipe(h->intf, pipe));
}

static void async_rl_entry_observer(CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info) {
    (void)observer;
    (void)activity;
    pakon_usb_handle_t *h = (pakon_usb_handle_t *)info;
    pthread_mutex_lock(&h->async_mu);
    h->async_ready = true;
    bool should_stop = h->async_stop_requested;
    CFRunLoopRef rl = h->async_rl;
    if (rl) CFRetain(rl);
    pthread_cond_broadcast(&h->async_cv);
    pthread_mutex_unlock(&h->async_mu);
    if (should_stop && rl) {
        CFRunLoopStop(rl);
        CFRunLoopWakeUp(rl);
    }
    if (rl) CFRelease(rl);
}

static void *async_thread_main(void *arg) {
    pakon_usb_handle_t *h = (pakon_usb_handle_t *)arg;
    CFRunLoopSourceRef src = NULL;
    IOReturn ret = (*h->intf)->CreateInterfaceAsyncEventSource(h->intf, &src);

    if (ret != kIOReturnSuccess || !src) {
        if (src) CFRelease(src);
        pthread_mutex_lock(&h->async_mu);
        h->async_init_ret = ret;
        h->async_src = NULL;
        h->async_ready = true;
        pthread_cond_broadcast(&h->async_cv);
        pthread_mutex_unlock(&h->async_mu);
        handle_release(h);
        return NULL;
    }

    CFRunLoopRef rl = CFRunLoopGetCurrent();
    CFRunLoopAddSource(rl, src, kCFRunLoopDefaultMode);

    CFRunLoopObserverContext obs_ctx = {0, h, NULL, NULL, NULL};
    CFRunLoopObserverRef obs = CFRunLoopObserverCreate(
        kCFAllocatorDefault, kCFRunLoopEntry, false, 0, async_rl_entry_observer, &obs_ctx);
    if (obs) {
        CFRunLoopAddObserver(rl, obs, kCFRunLoopDefaultMode);
    }

    pthread_mutex_lock(&h->async_mu);
    h->async_init_ret = ret;
    h->async_rl = rl;
    CFRetain(h->async_rl);
    h->async_src = src;
    bool early_stop = h->async_stop_requested;
    if (!obs || early_stop) {
        h->async_ready = true;
        pthread_cond_broadcast(&h->async_cv);
    }
    pthread_mutex_unlock(&h->async_mu);

    if (!early_stop) {
        CFRunLoopRun();
    }

    if (obs) {
        CFRunLoopRemoveObserver(rl, obs, kCFRunLoopDefaultMode);
        CFRelease(obs);
    }
    CFRunLoopRemoveSource(rl, src, kCFRunLoopDefaultMode);

    pthread_mutex_lock(&h->async_mu);
    if (!h->async_ready) {
        h->async_ready = true;
        pthread_cond_broadcast(&h->async_cv);
    }
    h->async_src = NULL;
    if (h->async_rl) {
        CFRelease(h->async_rl);
        h->async_rl = NULL;
    }
    pthread_mutex_unlock(&h->async_mu);

    CFRelease(src);
    handle_release(h);
    return NULL;
}

pakon_usb_status_t pakon_usb_async_start(pakon_usb_handle_t *h, char *err_buf, size_t err_len) {
    if (!h || !h->intf) return PAKON_USB_NO_DEVICE;
    pthread_mutex_lock(&h->async_mu);
    while (h->async_stopping) {
        pthread_cond_wait(&h->async_cv, &h->async_mu);
    }
    if (h->async_starting || h->async_running) {
        bool running = h->async_running;
        pthread_mutex_unlock(&h->async_mu);
        if (running) return PAKON_USB_OK;
        set_err(err_buf, err_len, "async event loop is already starting");
        return PAKON_USB_ERROR;
    }
    // Preserve async_inflight if orphaned URBs remain from a prior timed-out stop.
    // Restarting with non-zero inflight URBs would corrupt completion accounting and risk premature teardown.
    if (h->async_inflight > 0) {
        size_t orphaned = h->async_inflight;
        pthread_mutex_unlock(&h->async_mu);
        set_err(err_buf, err_len, "cannot restart async loop with %zu orphaned in-flight read(s)", orphaned);
        return PAKON_USB_ERROR;
    }

    h->async_starting = true;
    h->async_ready = false;
    h->async_stop_requested = false;
    h->async_init_ret = kIOReturnSuccess;
    h->async_src = NULL;
    h->refcount++; // owned by async_thread_main
    pthread_mutex_unlock(&h->async_mu);

    if (pthread_create(&h->async_thread, NULL, async_thread_main, h) != 0) {
        pthread_mutex_lock(&h->async_mu);
        h->async_starting = false;
        pthread_cond_broadcast(&h->async_cv);
        pthread_mutex_unlock(&h->async_mu);
        handle_release(h);
        set_err(err_buf, err_len, "pthread_create failed");
        return PAKON_USB_ERROR;
    }

    pthread_mutex_lock(&h->async_mu);
    while (!h->async_ready) {
        pthread_cond_wait(&h->async_cv, &h->async_mu);
    }
    IOReturn init_ret = h->async_init_ret;
    bool has_src = (h->async_src != NULL);
    pthread_mutex_unlock(&h->async_mu);

    if (init_ret != kIOReturnSuccess || !has_src) {
        pthread_join(h->async_thread, NULL);
        pthread_mutex_lock(&h->async_mu);
        h->async_starting = false;
        pthread_cond_broadcast(&h->async_cv);
        pthread_mutex_unlock(&h->async_mu);
        if (init_ret != kIOReturnSuccess) {
            set_err(err_buf, err_len, "CreateInterfaceAsyncEventSource failed: 0x%08x", init_ret);
            return map_ioreturn(init_ret);
        }
        set_err(err_buf, err_len, "CreateInterfaceAsyncEventSource returned NULL source");
        return PAKON_USB_ERROR;
    }
    pthread_mutex_lock(&h->async_mu);
    h->async_running = true;
    h->async_starting = false;
    pthread_cond_broadcast(&h->async_cv);
    pthread_mutex_unlock(&h->async_mu);
    return PAKON_USB_OK;
}

void pakon_usb_async_stop(pakon_usb_handle_t *h) {
    if (!h) return;
    pthread_mutex_lock(&h->async_mu);
    while (h->async_stopping || h->async_starting) {
        pthread_cond_wait(&h->async_cv, &h->async_mu);
    }
    if (!h->async_running) {
        h->async_stop_requested = true;
        pthread_mutex_unlock(&h->async_mu);
        return;
    }
    // Set stop/stopping flags BEFORE unlocking and AbortPipe so concurrent stoppers wait
    // instead of double-joining async_thread, and racing async_read calls cannot slip past abort.
    h->async_stopping = true;
    h->async_stop_requested = true;
    bool has_pipe = (h->pipe_img_in != 0 && h->intf != NULL);
    uint8_t pipe = h->pipe_img_in;
    IOUSBInterfaceInterface650 **intf = h->intf;
    pthread_mutex_unlock(&h->async_mu);

    if (has_pipe) {
        (void)(*intf)->AbortPipe(intf, pipe);
    }

    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_nsec += 500L * 1000L * 1000L;
    if (deadline.tv_nsec >= 1000000000L) {
        deadline.tv_sec += 1;
        deadline.tv_nsec -= 1000000000L;
    }

    pthread_mutex_lock(&h->async_mu);
    while (h->async_inflight > 0) {
        if (pthread_cond_timedwait(&h->async_cv, &h->async_mu, &deadline) == ETIMEDOUT) {
            break;
        }
    }
    CFRunLoopRef rl = h->async_rl;
    if (rl) CFRetain(rl);
    pthread_mutex_unlock(&h->async_mu);

    if (rl) {
        CFRunLoopStop(rl);
        CFRunLoopWakeUp(rl);
        CFRelease(rl);
    }
    pthread_join(h->async_thread, NULL);

    pthread_mutex_lock(&h->async_mu);
    h->async_running = false;
    h->async_stopping = false;
    pthread_cond_broadcast(&h->async_cv);
    pthread_mutex_unlock(&h->async_mu);
}

static void async_read_trampoline(void *refcon, IOReturn result, void *arg0) {
    pakon_async_req_t *req = (pakon_async_req_t *)refcon;
    uint32_t actual = (uint32_t)(uintptr_t)arg0;
    pakon_usb_status_t st = map_ioreturn(result);
    if (req) {
        pakon_usb_handle_t *h = req->h;
        pakon_async_read_cb cb = req->cb;
        void *ctx = req->ctx;
        void *buf_ctx = req->buf_ctx;
        free(req);
        if (cb) {
            cb(ctx, (int32_t)st, actual, buf_ctx);
        }
        if (h) {
            pthread_mutex_lock(&h->async_mu);
            if (h->async_inflight > 0) {
                h->async_inflight--;
            }
            if (h->async_inflight == 0) {
                pthread_cond_broadcast(&h->async_cv);
            }
            pthread_mutex_unlock(&h->async_mu);
            handle_release(h);
        }
    }
}

pakon_usb_status_t pakon_usb_async_read(
    pakon_usb_handle_t *h,
    uint8_t ep,
    uint8_t *buf,
    uint32_t length,
    uint32_t timeout_ms,
    pakon_async_read_cb cb,
    void *ctx,
    void *buf_ctx
) {
    if (!h) return PAKON_USB_NO_DEVICE;
    uint8_t pipe = pipe_for_ep(h, ep);
    if (pipe == 0) return PAKON_USB_ERROR;

    pakon_async_req_t *req = (pakon_async_req_t *)malloc(sizeof(pakon_async_req_t));
    if (!req) return PAKON_USB_ERROR;
    req->h = h;
    req->cb = cb;
    req->ctx = ctx;
    req->buf_ctx = buf_ctx;

    pthread_mutex_lock(&h->async_mu);
    if (!h->intf || !h->async_running || h->async_stop_requested || h->async_rl == NULL) {
        bool has_intf = (h->intf != NULL);
        bool rl_gone = (h->async_running && h->async_rl == NULL);
        pthread_mutex_unlock(&h->async_mu);
        free(req);
        if (!has_intf) return PAKON_USB_NO_DEVICE;
        if (rl_gone) return PAKON_USB_DISCONNECTED;
        return PAKON_USB_CANCELLED;
    }
    IOUSBInterfaceInterface650 **intf = h->intf;
    h->async_inflight++;
    h->refcount++; // owned by in-flight async request (released in trampoline or on error)
    pthread_mutex_unlock(&h->async_mu);

    IOReturn ret = (*intf)->ReadPipeAsyncTO(
        intf, pipe, buf, length, timeout_ms, timeout_ms, async_read_trampoline, req);
    if (ret != kIOReturnSuccess) {
        pthread_mutex_lock(&h->async_mu);
        if (h->async_inflight > 0) {
            h->async_inflight--;
        }
        if (h->async_inflight == 0) {
            pthread_cond_broadcast(&h->async_cv);
        }
        pthread_mutex_unlock(&h->async_mu);
        free(req);
        handle_release(h);
        return map_ioreturn(ret);
    }
    return PAKON_USB_OK;
}

// MARK: - Hotplug Monitor

struct pakon_usb_monitor {
    pakon_hotplug_cb cb;
    void *ctx;
    pthread_t thread;
    pthread_mutex_t mu;
    pthread_cond_t cv;
    bool ready;
    bool init_done;
    bool init_ok;
    bool stop_requested;
    CFRunLoopRef rl;
    IONotificationPortRef port;
    io_iterator_t match_iter;
    io_iterator_t term_iter;
};

static void drain_iter_and_notify(void *refcon, io_iterator_t iter) {
    pakon_usb_monitor_t *m = (pakon_usb_monitor_t *)refcon;
    io_service_t obj;
    bool any = false;
    while ((obj = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        IOObjectRelease(obj);
        any = true;
    }
    if (any && m && m->cb) {
        m->cb(m->ctx);
    }
}

static void monitor_rl_entry_observer(CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info) {
    (void)observer;
    (void)activity;
    pakon_usb_monitor_t *m = (pakon_usb_monitor_t *)info;
    pthread_mutex_lock(&m->mu);
    m->ready = true;
    bool should_stop = m->stop_requested;
    CFRunLoopRef rl = m->rl;
    if (rl) CFRetain(rl);
    pthread_cond_broadcast(&m->cv);
    pthread_mutex_unlock(&m->mu);
    if (should_stop && rl) {
        CFRunLoopStop(rl);
        CFRunLoopWakeUp(rl);
    }
    if (rl) CFRelease(rl);
}

static void *monitor_thread_main(void *arg) {
    pakon_usb_monitor_t *m = (pakon_usb_monitor_t *)arg;
    m->port = IONotificationPortCreate(kIOMainPortDefault);
    if (!m->port) {
        pthread_mutex_lock(&m->mu);
        m->init_done = true;
        m->init_ok = false;
        m->ready = true;
        pthread_cond_broadcast(&m->cv);
        pthread_mutex_unlock(&m->mu);
        return NULL;
    }

    CFRunLoopRef rl = CFRunLoopGetCurrent();
    CFRunLoopSourceRef src = IONotificationPortGetRunLoopSource(m->port);
    CFRunLoopAddSource(rl, src, kCFRunLoopDefaultMode);

    kern_return_t kr_match = kIOReturnError;
    CFMutableDictionaryRef match1 = pakon_usb_create_match_dict(PAKON_VID, false, 0);
    if (match1) {
        kr_match = IOServiceAddMatchingNotification(
            m->port, kIOMatchedNotification, match1, drain_iter_and_notify, m, &m->match_iter);
        if (kr_match == KERN_SUCCESS && m->match_iter != IO_OBJECT_NULL) {
            io_service_t obj;
            while ((obj = IOIteratorNext(m->match_iter)) != IO_OBJECT_NULL) IOObjectRelease(obj);
        }
    }

    kern_return_t kr_term = kIOReturnError;
    CFMutableDictionaryRef match2 = pakon_usb_create_match_dict(PAKON_VID, false, 0);
    if (match2) {
        kr_term = IOServiceAddMatchingNotification(
            m->port, kIOTerminatedNotification, match2, drain_iter_and_notify, m, &m->term_iter);
        if (kr_term == KERN_SUCCESS && m->term_iter != IO_OBJECT_NULL) {
            io_service_t obj;
            while ((obj = IOIteratorNext(m->term_iter)) != IO_OBJECT_NULL) IOObjectRelease(obj);
        }
    }

    CFRunLoopObserverContext obs_ctx = {0, m, NULL, NULL, NULL};
    CFRunLoopObserverRef obs = NULL;
    bool ok = (kr_match == KERN_SUCCESS && kr_term == KERN_SUCCESS &&
               m->match_iter != IO_OBJECT_NULL && m->term_iter != IO_OBJECT_NULL);
    if (ok) {
        obs = CFRunLoopObserverCreate(
            kCFAllocatorDefault, kCFRunLoopEntry, false, 0, monitor_rl_entry_observer, &obs_ctx);
        if (!obs) {
            ok = false;
        }
    }
    if (!ok) {
        CFRunLoopRemoveSource(rl, src, kCFRunLoopDefaultMode);
        if (m->match_iter) { IOObjectRelease(m->match_iter); m->match_iter = IO_OBJECT_NULL; }
        if (m->term_iter) { IOObjectRelease(m->term_iter); m->term_iter = IO_OBJECT_NULL; }
        if (m->port) { IONotificationPortDestroy(m->port); m->port = NULL; }
        pthread_mutex_lock(&m->mu);
        m->init_done = true;
        m->init_ok = false;
        m->ready = true;
        pthread_cond_broadcast(&m->cv);
        pthread_mutex_unlock(&m->mu);
        return NULL;
    }

    CFRunLoopAddObserver(rl, obs, kCFRunLoopDefaultMode);

    pthread_mutex_lock(&m->mu);
    m->rl = rl;
    CFRetain(m->rl);
    m->init_done = true;
    m->init_ok = true;
    bool early_stop = m->stop_requested;
    if (early_stop) {
        m->ready = true;
        pthread_cond_broadcast(&m->cv);
    }
    pthread_mutex_unlock(&m->mu);

    if (!early_stop) {
        CFRunLoopRun();
    }

    CFRunLoopRemoveObserver(rl, obs, kCFRunLoopDefaultMode);
    CFRelease(obs);

    pthread_mutex_lock(&m->mu);
    if (!m->ready) {
        m->ready = true;
        pthread_cond_broadcast(&m->cv);
    }
    if (m->rl) {
        CFRelease(m->rl);
        m->rl = NULL;
    }
    pthread_mutex_unlock(&m->mu);

    CFRunLoopRemoveSource(rl, src, kCFRunLoopDefaultMode);
    if (m->match_iter) { IOObjectRelease(m->match_iter); m->match_iter = IO_OBJECT_NULL; }
    if (m->term_iter) { IOObjectRelease(m->term_iter); m->term_iter = IO_OBJECT_NULL; }
    if (m->port) { IONotificationPortDestroy(m->port); m->port = NULL; }
    return NULL;
}

pakon_usb_monitor_t *pakon_usb_monitor_start(pakon_hotplug_cb cb, void *ctx) {
    pakon_usb_monitor_t *m = (pakon_usb_monitor_t *)calloc(1, sizeof(pakon_usb_monitor_t));
    if (!m) return NULL;
    m->cb = cb;
    m->ctx = ctx;
    pthread_mutex_init(&m->mu, NULL);
    pthread_cond_init(&m->cv, NULL);
    if (pthread_create(&m->thread, NULL, monitor_thread_main, m) != 0) {
        pthread_mutex_destroy(&m->mu);
        pthread_cond_destroy(&m->cv);
        free(m);
        return NULL;
    }
    pthread_mutex_lock(&m->mu);
    while (!m->ready || !m->init_done) pthread_cond_wait(&m->cv, &m->mu);
    bool ok = m->init_ok;
    pthread_mutex_unlock(&m->mu);
    if (!ok) {
        pthread_join(m->thread, NULL);
        pthread_mutex_destroy(&m->mu);
        pthread_cond_destroy(&m->cv);
        free(m);
        return NULL;
    }
    return m;
}

void pakon_usb_monitor_stop(pakon_usb_monitor_t *m) {
    if (!m) return;
    pthread_mutex_lock(&m->mu);
    m->stop_requested = true;
    CFRunLoopRef rl = m->rl;
    if (rl) CFRetain(rl);
    pthread_mutex_unlock(&m->mu);
    if (rl) {
        CFRunLoopStop(rl);
        CFRunLoopWakeUp(rl);
        CFRelease(rl);
    }
    pthread_join(m->thread, NULL);
    pthread_mutex_destroy(&m->mu);
    pthread_cond_destroy(&m->cv);
    free(m);
}
