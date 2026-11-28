#include "MSJavaBridge.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum {
    CLASS_CAPACITY = 1024,
    METHOD_CAPACITY = 128,
    MAX_CHANNEL_TOPIC = 4096,
    MAX_CHANNEL_CONTENT = 1024 * 1024
};
static pthread_mutex_t adapter_lock = PTHREAD_MUTEX_INITIALIZER;
static char installed_class[CLASS_CAPACITY];
static char installed_method[METHOD_CAPACITY];
static int installed;
static int active;

static void bridge_buffer_free(void *buffer) {
    ms_bridge_free_net_buffer((uint8_t *)buffer, 0);
}

static int bridge_native_net(const void *req_json, size_t req_json_len,
                             const void *req_body, size_t req_body_len,
                             void **resp_meta, size_t *resp_meta_len,
                             void **resp_body, size_t *resp_body_len) {
    if (resp_meta) *resp_meta = NULL;
    if (resp_meta_len) *resp_meta_len = 0;
    if (resp_body) *resp_body = NULL;
    if (resp_body_len) *resp_body_len = 0;
    if (!req_json || req_json_len == 0 || req_json_len > MS_JAVA_NET_MAX_METADATA ||
        (req_body_len > 0 && !req_body) || req_body_len > MS_JAVA_NET_MAX_REQUEST_BODY ||
        !resp_meta || !resp_meta_len || !resp_body || !resp_body_len) {
        return -1;
    }
    if (memchr(req_json, 0, req_json_len) != NULL) {
        return -1;
    }
    char *json_cstr = (char *)malloc(req_json_len + 1);
    if (!json_cstr) return -1;
    memcpy(json_cstr, req_json, req_json_len);
    json_cstr[req_json_len] = '\0';

    char *out_meta = NULL;
    uint8_t *out_body = NULL;
    size_t out_body_len = 0;
    ms_bridge_invoke_net(json_cstr, (const uint8_t *)req_body, req_body_len,
                         &out_meta, &out_body, &out_body_len);
    free(json_cstr);

    if (!out_meta) {
        if (out_body) ms_bridge_free_net_buffer(out_body, out_body_len);
        return -1;
    }
    size_t meta_len = strlen(out_meta);
    if (meta_len == 0 || meta_len > MS_JAVA_NET_MAX_METADATA ||
        out_body_len > MS_JAVA_NET_MAX_RESPONSE_BODY ||
        (out_body_len > 0 && !out_body)) {
        ms_bridge_free_net_buffer((uint8_t *)out_meta, meta_len);
        if (out_body) ms_bridge_free_net_buffer(out_body, out_body_len);
        return -1;
    }
    *resp_meta = out_meta;
    *resp_meta_len = meta_len;
    *resp_body = out_body;
    *resp_body_len = out_body_len;
    return 0;
}

static void bridge_native_channel(const char *topic, size_t topic_len,
                                  const char *content, size_t content_len) {
    if (!topic || !content || topic_len == 0 || topic_len > MAX_CHANNEL_TOPIC ||
        content_len > MAX_CHANNEL_CONTENT) {
        return;
    }
    if (memchr(topic, 0, topic_len) != NULL || (content_len > 0 && memchr(content, 0, content_len) != NULL)) {
        return;
    }
    char *topic_cstr = (char *)malloc(topic_len + 1);
    char *content_cstr = (char *)malloc(content_len + 1);
    if (!topic_cstr || !content_cstr) {
        free(topic_cstr);
        free(content_cstr);
        return;
    }
    memcpy(topic_cstr, topic, topic_len);
    topic_cstr[topic_len] = '\0';
    if (content_len > 0) memcpy(content_cstr, content, content_len);
    content_cstr[content_len] = '\0';
    ms_bridge_invoke_channel(topic_cstr, content_cstr);
    free(topic_cstr);
    free(content_cstr);
}

static int bridge_status(int status) {
    switch (status) {
        case MS_JAVA_OK: return MS_BRIDGE_OK;
        case MS_JAVA_ARGUMENT: return MS_BRIDGE_INVALID_ARG;
        case MS_JAVA_NOT_STARTED: return MS_BRIDGE_NOT_STARTED;
        case MS_JAVA_CLASS_NOT_FOUND: return MS_BRIDGE_CLASS_NOT_FOUND;
        case MS_JAVA_METHOD_NOT_FOUND: return MS_BRIDGE_METHOD_NOT_FOUND;
        case MS_JAVA_EXCEPTION: return MS_BRIDGE_JAVA_EXCEPTION;
        case MS_JAVA_BUFFER:
        case MS_JAVA_LIMIT: return MS_BRIDGE_BUFFER_TOO_SMALL;
        default: return MS_BRIDGE_JNI_ERROR;
    }
}

int ms_java_bridge_dispatch_owned(const char *action, const char *payload_json,
                                  char **output, size_t *length) {
    if (output) *output = NULL;
    if (length) *length = 0;
    if (!action || !payload_json || !output || !length) return MS_BRIDGE_INVALID_ARG;
    char class_name[CLASS_CAPACITY], method_name[METHOD_CAPACITY];
    pthread_mutex_lock(&adapter_lock);
    int available = installed && active;
    if (available) {
        memcpy(class_name, installed_class, sizeof(class_name));
        memcpy(method_name, installed_method, sizeof(method_name));
    }
    pthread_mutex_unlock(&adapter_lock);
    if (!available) return MS_BRIDGE_NOT_STARTED;
    int result = bridge_status(ms_java_call_string2_owned(class_name, method_name,
                                                         action, payload_json,
                                                         MS_JAVA_MAX_STRING_BYTES,
                                                         output, length));
    if (result == MS_BRIDGE_OK && memchr(*output, 0, *length)) {
        ms_java_free_string(*output);
        *output = NULL;
        *length = 0;
        return MS_BRIDGE_JNI_ERROR;
    }
    return result;
}

static int dispatch_fixed(const char *action, const char *payload_json,
                           char *output, size_t capacity, size_t *needed) {
    if (needed) *needed = 0;
    if (output && capacity) output[0] = 0;
    if ((!output && capacity) || !action || !payload_json) return MS_BRIDGE_INVALID_ARG;
    char *owned = NULL;
    size_t length = 0;
    int result = ms_java_bridge_dispatch_owned(action, payload_json, &owned, &length);
    if (result != MS_BRIDGE_OK) return result;
    if (needed) *needed = length;
    if (length >= capacity) result = MS_BRIDGE_BUFFER_TOO_SMALL;
    else memcpy(output, owned, length + 1);
    ms_java_free_string(owned);
    return result;
}

int ms_java_bridge_install(const char *class_name, const char *method_name) {
    if (!class_name || !*class_name || !method_name || !*method_name ||
        strlen(class_name) >= CLASS_CAPACITY || strlen(method_name) >= METHOD_CAPACITY)
        return MS_BRIDGE_INVALID_ARG;
    /* Resolve without the adapter lock: JVM class initialization may call back
     * into native code. Neither JNIEnv nor Java local references are retained. */
    int result = bridge_status(ms_java_check_string2(class_name, method_name));
    if (result != MS_BRIDGE_OK) return result;
    pthread_mutex_lock(&adapter_lock);
    strcpy(installed_class, class_name);
    strcpy(installed_method, method_name);
    installed = 1;
    active = 1;
    ms_java_register_native_net(bridge_native_net, bridge_buffer_free);
    ms_java_register_native_channel(bridge_native_channel);
    ms_bridge_register_dispatchers(dispatch_fixed, ms_java_bridge_dispatch_owned);
    pthread_mutex_unlock(&adapter_lock);
    return MS_BRIDGE_OK;
}

void ms_java_bridge_set_active(int enabled) {
    pthread_mutex_lock(&adapter_lock);
    active = installed && enabled != 0;
    ms_bridge_set_vm_available(active);
    pthread_mutex_unlock(&adapter_lock);
}

void ms_java_bridge_uninstall(void) {
    pthread_mutex_lock(&adapter_lock);
    installed = 0;
    active = 0;
    installed_class[0] = 0;
    installed_method[0] = 0;
    ms_java_register_native_net(NULL, NULL);
    ms_java_register_native_channel(NULL);
    ms_bridge_register_dispatcher(NULL);
    pthread_mutex_unlock(&adapter_lock);
}
