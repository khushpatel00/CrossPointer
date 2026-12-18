//
//  CrossPointerUSB.c
//  CrossPointer USB Communication
//
//  C implementation for USB communication using libusb
//

#include "CrossPointerUSB.h"
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <stdio.h>

struct cp_usb_context {
    libusb_context *libusb_ctx;
    libusb_device_handle *dev_handle;
    cp_usb_device_info_t device_info;
    cp_usb_state_t state;
    bool running;
    bool should_reconnect;
    int reconnect_attempts;
    
    pthread_t read_thread;
    pthread_mutex_t write_mutex;
    pthread_cond_t write_cond;
    
    // Write queue
    struct write_request {
        uint8_t *data;
        size_t length;
        void (*completion)(cp_usb_error_t, void *);
        void *user_data;
        struct write_request *next;
    } *write_queue_head, *write_queue_tail;
    bool writing;
    
    // Callbacks
    cp_usb_data_callback_t data_callback;
    void *data_user_data;
    cp_usb_state_callback_t state_callback;
    void *state_user_data;
    cp_usb_error_callback_t error_callback;
    void *error_user_data;
    cp_usb_device_callback_t device_callback;
    void *device_user_data;
    
    // Statistics
    cp_usb_stats_t stats;
};

// Forward declarations
static void *read_thread_func(void *arg);
static void process_write_queue(cp_usb_context_t *ctx);
static void set_state(cp_usb_context_t *ctx, cp_usb_state_t new_state);
static void handle_disconnection(cp_usb_context_t *ctx, cp_usb_error_t error);
static int find_and_open_device(cp_usb_context_t *ctx);
static void send_handshake(cp_usb_context_t *ctx);

// Create context
cp_usb_context_t *cp_usb_create(void) {
    cp_usb_context_t *ctx = calloc(1, sizeof(cp_usb_context_t));
    if (!ctx) return NULL;
    
    ctx->state = CP_USB_STATE_DISCONNECTED;
    ctx->running = false;
    ctx->should_reconnect = false;
    ctx->reconnect_attempts = 0;
    ctx->dev_handle = NULL;
    ctx->libusb_ctx = NULL;
    ctx->write_queue_head = NULL;
    ctx->write_queue_tail = NULL;
    ctx->writing = false;
    
    pthread_mutex_init(&ctx->write_mutex, NULL);
    pthread_cond_init(&ctx->write_cond, NULL);
    
    return ctx;
}

// Destroy context
void cp_usb_destroy(cp_usb_context_t *ctx) {
    if (!ctx) return;
    
    cp_usb_stop(ctx);
    
    pthread_mutex_destroy(&ctx->write_mutex);
    pthread_cond_destroy(&ctx->write_cond);
    
    free(ctx);
}

// Set callbacks
void cp_usb_set_data_callback(cp_usb_context_t *ctx, cp_usb_data_callback_t callback, void *user_data) {
    if (!ctx) return;
    ctx->data_callback = callback;
    ctx->data_user_data = user_data;
}

void cp_usb_set_state_callback(cp_usb_context_t *ctx, cp_usb_state_callback_t callback, void *user_data) {
    if (!ctx) return;
    ctx->state_callback = callback;
    ctx->state_user_data = user_data;
}

void cp_usb_set_error_callback(cp_usb_context_t *ctx, cp_usb_error_callback_t callback, void *user_data) {
    if (!ctx) return;
    ctx->error_callback = callback;
    ctx->error_user_data = user_data;
}

void cp_usb_set_device_callback(cp_usb_context_t *ctx, cp_usb_device_callback_t callback, void *user_data) {
    if (!ctx) return;
    ctx->device_callback = callback;
    ctx->device_user_data = user_data;
}

// Set state and notify callback
static void set_state(cp_usb_context_t *ctx, cp_usb_state_t new_state) {
    if (ctx->state == new_state) return;
    ctx->state = new_state;
    if (ctx->state_callback) {
        ctx->state_callback(new_state, ctx->state_user_data);
    }
}

// Start USB communication
cp_usb_error_t cp_usb_start(cp_usb_context_t *ctx) {
    if (!ctx || ctx->running) return CP_USB_ERROR_INVALID_PARAM;
    
    int result = libusb_init(&ctx->libusb_ctx);
    if (result != LIBUSB_SUCCESS) {
        return CP_USB_ERROR_INIT;
    }
    
    libusb_set_option(ctx->libusb_ctx, LIBUSB_OPTION_LOG_LEVEL, LIBUSB_LOG_LEVEL_WARNING);
    
    ctx->running = true;
    ctx->should_reconnect = true;
    ctx->reconnect_attempts = 0;
    
    // Start discovery in background
    int thread_result = pthread_create(&ctx->read_thread, NULL, read_thread_func, ctx);
    if (thread_result != 0) {
        libusb_exit(ctx->libusb_ctx);
        ctx->libusb_ctx = NULL;
        ctx->running = false;
        return CP_USB_ERROR_INIT;
    }
    
    return CP_USB_SUCCESS;
}

// Stop USB communication
void cp_usb_stop(cp_usb_context_t *ctx) {
    if (!ctx || !ctx->running) return;
    
    ctx->running = false;
    ctx->should_reconnect = false;
    
    // Cancel any pending transfers
    if (ctx->dev_handle) {
        libusb_cancel_transfer(ctx->dev_handle);
    }
    
    // Wait for read thread
    pthread_join(ctx->read_thread, NULL);
    
    // Close device
    if (ctx->dev_handle) {
        libusb_release_interface(ctx->dev_handle, 0);
        libusb_close(ctx->dev_handle);
        ctx->dev_handle = NULL;
    }
    
    // Cleanup libusb
    if (ctx->libusb_ctx) {
        libusb_exit(ctx->libusb_ctx);
        ctx->libusb_ctx = NULL;
    }
    
    // Clear write queue
    pthread_mutex_lock(&ctx->write_mutex);
    struct write_request *req = ctx->write_queue_head;
    while (req) {
        struct write_request *next = req->next;
        free(req->data);
        free(req);
        req = next;
    }
    ctx->write_queue_head = NULL;
    ctx->write_queue_tail = NULL;
    pthread_mutex_unlock(&ctx->write_mutex);
    
    set_state(ctx, CP_USB_STATE_DISCONNECTED);
}

// Read thread - handles device discovery, connection, and reading
static void *read_thread_func(void *arg) {
    cp_usb_context_t *ctx = (cp_usb_context_t *)arg;
    
    while (ctx->running && ctx->should_reconnect) {
        if (ctx->state != CP_USB_STATE_CONNECTED) {
            set_state(ctx, CP_USB_STATE_DISCOVERING);
            
            int result = find_and_open_device(ctx);
            if (result == CP_USB_SUCCESS) {
                send_handshake(ctx);
                // Connected - read loop will continue below
            } else {
                if (ctx->should_reconnect && ctx->running) {
                    ctx->reconnect_attempts++;
                    if (ctx->reconnect_attempts >= 10) {
                        set_state(ctx, CP_USB_STATE_FAILED);
                        if (ctx->error_callback) {
                            ctx->error_callback(CP_USB_ERROR_NOT_FOUND, ctx->error_user_data);
                        }
                        break;
                    }
                    set_state(ctx, CP_USB_STATE_RECONNECTING);
                    sleep(1);
                }
            }
        }
        
        // Read loop
        if (ctx->dev_handle && ctx->state == CP_USB_STATE_CONNECTED) {
            uint8_t buffer[MAX_PACKET_SIZE * 4];
            int transferred = 0;
            int result = libusb_bulk_transfer(ctx->dev_handle, USB_ENDPOINT_IN, buffer, sizeof(buffer), &transferred, TRANSFER_TIMEOUT_MS);
            
            if (!ctx->running || ctx->state != CP_USB_STATE_CONNECTED) break;
            
            if (result == LIBUSB_SUCCESS && transferred > 0) {
                ctx->stats.bytes_received += transferred;
                ctx->stats.packets_received++;
                if (ctx->data_callback) {
                    ctx->data_callback(buffer, transferred, ctx->data_user_data);
                }
            } else if (result == LIBUSB_ERROR_TIMEOUT) {
                continue; // Normal, keep reading
            } else if (result == LIBUSB_ERROR_NO_DEVICE || result == LIBUSB_ERROR_PIPE || result == LIBUSB_ERROR_OVERFLOW) {
                handle_disconnection(ctx, CP_USB_ERROR_DISCONNECTED);
                break;
            } else if (result < 0) {
                if (ctx->error_callback) {
                    ctx->error_callback(CP_USB_ERROR_TRANSFER, ctx->error_user_data);
                }
                ctx->stats.errors++;
                usleep(100000); // 100ms delay
            }
        } else {
            usleep(100000); // Wait before retrying
        }
    }
    
    return NULL;
}

// Find and open CrossPointer device
static int find_and_open_device(cp_usb_context_t *ctx) {
    libusb_device **list;
    ssize_t count = libusb_get_device_list(ctx->libusb_ctx, &list);
    if (count < 0) return CP_USB_ERROR_NOT_FOUND;
    
    for (ssize_t i = 0; i < count; i++) {
        libusb_device *device = list[i];
        struct libusb_device_descriptor desc;
        int result = libusb_get_device_descriptor(device, &desc);
        if (result != LIBUSB_SUCCESS) continue;
        
        // Check for CrossPointer device
        if (desc.idVendor == CROSSPOINTER_VENDOR_ID && desc.idProduct == CROSSPOINTER_PRODUCT_ID) {
            // Found it
            libusb_device_handle *handle;
            result = libusb_open(device, &handle);
            if (result != LIBUSB_SUCCESS) {
                libusb_free_device_list(list, 1);
                return CP_USB_ERROR_OPEN;
            }
            
            ctx->dev_handle = handle;
            
            // Get device info
            ctx->device_info.vendor_id = desc.idVendor;
            ctx->device_info.product_id = desc.idProduct;
            ctx->device_info.bus_number = libusb_get_bus_number(device);
            ctx->device_info.device_address = libusb_get_device_address(device);
            ctx->device_info.speed = libusb_get_device_speed(device);
            ctx->device_info.serial_number[0] = '\0';
            
            if (desc.iSerialNumber > 0) {
                unsigned char serial[256];
                int r = libusb_get_string_descriptor_ascii(handle, desc.iSerialNumber, serial, sizeof(serial));
                if (r > 0) {
                    strncpy(ctx->device_info.serial_number, (char *)serial, sizeof(ctx->device_info.serial_number) - 1);
                }
            }
            
            // Set configuration
            result = libusb_set_configuration(handle, 1);
            if (result != LIBUSB_SUCCESS && result != LIBUSB_ERROR_BUSY) {
                // Try to detach kernel driver
                if (libusb_kernel_driver_active(handle, 0) == 1) {
                    int detach = libusb_detach_kernel_driver(handle, 0);
                    if (detach != LIBUSB_SUCCESS) {
                        libusb_close(handle);
                        libusb_free_device_list(list, 1);
                        return CP_USB_ERROR_KERNEL_DRIVER;
                    }
                    result = libusb_set_configuration(handle, 1);
                    if (result != LIBUSB_SUCCESS) {
                        libusb_close(handle);
                        libusb_free_device_list(list, 1);
                        return CP_USB_ERROR_CONFIG;
                    }
                } else {
                    libusb_close(handle);
                    libusb_free_device_list(list, 1);
                    return CP_USB_ERROR_CONFIG;
                }
            }
            
            // Claim interface
            result = libusb_claim_interface(handle, 0);
            if (result != LIBUSB_SUCCESS) {
                libusb_close(handle);
                libusb_free_device_list(list, 1);
                return CP_USB_ERROR_CLAIM;
            }
            
            libusb_free_device_list(list, 1);
            
            ctx->reconnect_attempts = 0;
            set_state(ctx, CP_USB_STATE_CONNECTED);
            
            if (ctx->device_callback) {
                ctx->device_callback(&ctx->device_info, ctx->device_user_data);
            }
            
            return CP_USB_SUCCESS;
        }
    }
    
    libusb_free_device_list(list, 1);
    return CP_USB_ERROR_NOT_FOUND;
}

// Handle disconnection
static void handle_disconnection(cp_usb_context_t *ctx, cp_usb_error_t error) {
    cp_usb_device_info_t old_info = ctx->device_info;
    
    if (ctx->dev_handle) {
        libusb_release_interface(ctx->dev_handle, 0);
        libusb_close(ctx->dev_handle);
        ctx->dev_handle = NULL;
    }
    
    memset(&ctx->device_info, 0, sizeof(ctx->device_info));
    set_state(ctx, CP_USB_STATE_DISCONNECTED);
    
    if (ctx->device_callback) {
        ctx->device_callback(&old_info, ctx->device_user_data);
    }
    
    if (ctx->error_callback) {
        ctx->error_callback(error, ctx->error_user_data);
    }
}

// Send handshake
static void send_handshake(cp_usb_context_t *ctx) {
    // Build handshake packet
    uint8_t packet[64];
    size_t offset = 0;
    
    // Header (24 bytes)
    uint32_t magic = 0x43505850; // "CPXP" little-endian
    memcpy(packet + offset, &magic, 4); offset += 4;
    packet[offset++] = 1; // version
    packet[offset++] = 0x01; // handshake type
    packet[offset++] = 0; packet[offset++] = 0; // padding
    
    // Payload length placeholder
    size_t payload_len_offset = offset;
    offset += 4;
    
    uint32_t seq = 1; // sequence
    memcpy(packet + offset, &seq, 4); offset += 4;
    
    uint64_t timestamp = 0; // timestamp
    memcpy(packet + offset, &timestamp, 8); offset += 8;
    
    // Handshake payload (12 bytes)
    packet[offset++] = 0; // client type (0 = Mac)
    packet[offset++] = 0; packet[offset++] = 0; packet[offset++] = 0; // padding
    
    // Screen dimensions (will be filled by caller)
    uint16_t width = 1920, height = 1080, scale = 65536;
    memcpy(packet + offset, &width, 2); offset += 2;
    memcpy(packet + offset, &height, 2); offset += 2;
    memcpy(packet + offset, &scale, 2); offset += 2;
    
    uint32_t capabilities = 0xFF; // all capabilities
    memcpy(packet + offset, &capabilities, 4); offset += 4;
    
    // Fill in payload length
    uint32_t payload_len = offset - payload_len_offset - 4;
    memcpy(packet + payload_len_offset, &payload_len, 4);
    
    // Send
    cp_usb_send(ctx, packet, offset);
}

// Send data (synchronous)
cp_usb_error_t cp_usb_send(cp_usb_context_t *ctx, const uint8_t *data, size_t length) {
    if (!ctx || !ctx->dev_handle || ctx->state != CP_USB_STATE_CONNECTED) {
        return CP_USB_ERROR_DISCONNECTED;
    }
    
    int transferred = 0;
    int result = libusb_bulk_transfer(ctx->dev_handle, USB_ENDPOINT_OUT, (unsigned char *)data, (int)length, &transferred, TRANSFER_TIMEOUT_MS);
    
    if (result == LIBUSB_SUCCESS) {
        ctx->stats.bytes_sent += transferred;
        ctx->stats.packets_sent++;
        return CP_USB_SUCCESS;
    } else if (result == LIBUSB_ERROR_TIMEOUT) {
        return CP_USB_ERROR_TIMEOUT;
    } else if (result == LIBUSB_ERROR_NO_DEVICE || result == LIBUSB_ERROR_PIPE) {
        handle_disconnection(ctx, CP_USB_ERROR_DISCONNECTED);
        return CP_USB_ERROR_DISCONNECTED;
    } else {
        ctx->stats.errors++;
        return CP_USB_ERROR_TRANSFER;
    }
}

// Send data (asynchronous)
cp_usb_error_t cp_usb_send_async(cp_usb_context_t *ctx, const uint8_t *data, size_t length, void (*completion)(cp_usb_error_t, void *), void *user_data) {
    if (!ctx) return CP_USB_ERROR_INVALID_PARAM;
    
    struct write_request *req = calloc(1, sizeof(struct write_request));
    if (!req) return CP_USB_ERROR_INVALID_PARAM;
    
    req->data = malloc(length);
    if (!req->data) {
        free(req);
        return CP_USB_ERROR_INVALID_PARAM;
    }
    memcpy(req->data, data, length);
    req->length = length;
    req->completion = completion;
    req->user_data = user_data;
    req->next = NULL;
    
    pthread_mutex_lock(&ctx->write_mutex);
    if (ctx->write_queue_tail) {
        ctx->write_queue_tail->next = req;
    } else {
        ctx->write_queue_head = req;
    }
    ctx->write_queue_tail = req;
    
    if (!ctx->writing) {
        process_write_queue(ctx);
    }
    pthread_mutex_unlock(&ctx->write_mutex);
    
    return CP_USB_SUCCESS;
}

// Process write queue
static void process_write_queue(cp_usb_context_t *ctx) {
    if (ctx->writing || !ctx->write_queue_head) return;
    
    struct write_request *req = ctx->write_queue_head;
    ctx->write_queue_head = req->next;
    if (!ctx->write_queue_head) {
        ctx->write_queue_tail = NULL;
    }
    ctx->writing = true;
    
    // Send in background (for simplicity, we do it synchronously here)
    // A full async implementation would use libusb_async_transfer
    cp_usb_error_t result = cp_usb_send(ctx, req->data, req->length);
    
    if (req->completion) {
        req->completion(result, req->user_data);
    }
    
    free(req->data);
    free(req);
    
    ctx->writing = false;
    
    // Process next
    if (ctx->write_queue_head) {
        process_write_queue(ctx);
    }
}

// Get state
cp_usb_state_t cp_usb_get_state(cp_usb_context_t *ctx) {
    return ctx ? ctx->state : CP_USB_STATE_DISCONNECTED;
}

// Get device info
const cp_usb_device_info_t *cp_usb_get_device_info(cp_usb_context_t *ctx) {
    return ctx ? &ctx->device_info : NULL;
}

// Get statistics
void cp_usb_get_stats(cp_usb_context_t *ctx, cp_usb_stats_t *stats) {
    if (ctx && stats) {
        *stats = ctx->stats;
    }
}
