//
//  CrossPointerUSB.h
//  CrossPointer USB Communication
//
//  C interface for USB communication using libusb
//

#ifndef CrossPointerUSB_h
#define CrossPointerUSB_h

#include <stdint.h>
#include <stdbool.h>
#include <libusb-1.0/libusb.h>

#ifdef __cplusplus
extern "C" {
#endif

// Constants
#define CROSSPOINTER_VENDOR_ID  0x05AC
#define CROSSPOINTER_PRODUCT_ID 0x1234
#define USB_ENDPOINT_IN         0x81
#define USB_ENDPOINT_OUT        0x01
#define USB_ENDPOINT_INT_IN     0x82
#define MAX_PACKET_SIZE         512
#define TRANSFER_TIMEOUT_MS     5000

// Error codes
typedef enum {
    CP_USB_SUCCESS = 0,
    CP_USB_ERROR_INIT = -1,
    CP_USB_ERROR_NOT_FOUND = -2,
    CP_USB_ERROR_OPEN = -3,
    CP_USB_ERROR_CLAIM = -4,
    CP_USB_ERROR_CONFIG = -5,
    CP_USB_ERROR_TRANSFER = -6,
    CP_USB_ERROR_TIMEOUT = -7,
    CP_USB_ERROR_DISCONNECTED = -8,
    CP_USB_ERROR_KERNEL_DRIVER = -9,
    CP_USB_ERROR_INVALID_PARAM = -10
} cp_usb_error_t;

// Device info
typedef struct {
    uint16_t vendor_id;
    uint16_t product_id;
    uint8_t bus_number;
    uint8_t device_address;
    uint8_t speed;
    char serial_number[256];
} cp_usb_device_info_t;

// Connection state
typedef enum {
    CP_USB_STATE_DISCONNECTED = 0,
    CP_USB_STATE_DISCOVERING,
    CP_USB_STATE_CONNECTING,
    CP_USB_STATE_CONNECTED,
    CP_USB_STATE_RECONNECTING,
    CP_USB_STATE_FAILED
} cp_usb_state_t;

// Callback function types
typedef void (*cp_usb_data_callback_t)(const uint8_t *data, size_t length, void *user_data);
typedef void (*cp_usb_state_callback_t)(cp_usb_state_t state, void *user_data);
typedef void (*cp_usb_error_callback_t)(cp_usb_error_t error, void *user_data);
typedef void (*cp_usb_device_callback_t)(const cp_usb_device_info_t *info, void *user_data);

// Opaque context
typedef struct cp_usb_context cp_usb_context_t;

// Create and destroy context
cp_usb_context_t *cp_usb_create(void);
void cp_usb_destroy(cp_usb_context_t *ctx);

// Set callbacks
void cp_usb_set_data_callback(cp_usb_context_t *ctx, cp_usb_data_callback_t callback, void *user_data);
void cp_usb_set_state_callback(cp_usb_context_t *ctx, cp_usb_state_callback_t callback, void *user_data);
void cp_usb_set_error_callback(cp_usb_context_t *ctx, cp_usb_error_callback_t callback, void *user_data);
void cp_usb_set_device_callback(cp_usb_context_t *ctx, cp_usb_device_callback_t callback, void *user_data);

// Start/stop
cp_usb_error_t cp_usb_start(cp_usb_context_t *ctx);
void cp_usb_stop(cp_usb_context_t *ctx);

// Send data
cp_usb_error_t cp_usb_send(cp_usb_context_t *ctx, const uint8_t *data, size_t length);
cp_usb_error_t cp_usb_send_async(cp_usb_context_t *ctx, const uint8_t *data, size_t length, void (*completion)(cp_usb_error_t, void *), void *user_data);

// Get state
cp_usb_state_t cp_usb_get_state(cp_usb_context_t *ctx);
const cp_usb_device_info_t *cp_usb_get_device_info(cp_usb_context_t *ctx);

// Statistics
typedef struct {
    uint64_t bytes_sent;
    uint64_t bytes_received;
    uint64_t packets_sent;
    uint64_t packets_received;
    uint64_t errors;
} cp_usb_stats_t;

void cp_usb_get_stats(cp_usb_context_t *ctx, cp_usb_stats_t *stats);

#ifdef __cplusplus
}
#endif

#endif /* CrossPointerUSB_h */
