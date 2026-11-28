#include "MSJavaBridge.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static ms_native_net_fn stub_net_fn = NULL;
static ms_buffer_free_fn stub_free_fn = NULL;
static ms_native_channel_fn stub_channel_fn = NULL;
static int free_calls = 0;

int ms_java_start(ms_create_vm_fn create_vm, const char *classpath, const char *java_home) {
    (void)create_vm; (void)classpath; (void)java_home;
    return MS_JAVA_OK;
}
int ms_java_start_config(ms_create_vm_fn create_vm, const char *classpath, const char *java_home,
                         const char *tmp_dir, const char *library_path) {
    (void)create_vm; (void)classpath; (void)java_home; (void)tmp_dir; (void)library_path;
    return MS_JAVA_OK;
}
int ms_java_is_started(void) { return 1; }
int ms_java_check_string2(const char *class_name, const char *method_name) {
    (void)class_name; (void)method_name;
    return MS_JAVA_OK;
}
int ms_java_call_string2(const char *class_name, const char *method_name,
                         const char *first, const char *second,
                         char *output, size_t capacity, size_t *needed) {
    (void)class_name; (void)method_name; (void)first; (void)second;
    if (output && capacity) output[0] = 0;
    if (needed) *needed = 0;
    return MS_JAVA_OK;
}
int ms_java_call_string2_owned(const char *class_name, const char *method_name,
                               const char *first, const char *second,
                               size_t maximum_bytes, char **output, size_t *length) {
    (void)class_name; (void)method_name; (void)first; (void)second; (void)maximum_bytes;
    const char *msg = "{\"status\":\"ok\"}";
    size_t len = strlen(msg);
    *output = (char *)malloc(len + 1);
    assert(*output);
    memcpy(*output, msg, len + 1);
    *length = len;
    return MS_JAVA_OK;
}
void ms_java_free_string(char *output) { free(output); }
void ms_java_register_native_net(ms_native_net_fn handler, ms_buffer_free_fn free_fn) {
    stub_net_fn = handler;
    stub_free_fn = free_fn;
}
void ms_java_register_native_channel(ms_native_channel_fn handler) {
    stub_channel_fn = handler;
}

static void host_net(const char *req_json, const uint8_t *body, size_t body_len,
                     char **out_resp_json, uint8_t **out_body, size_t *out_body_len) {
    assert(req_json && strcmp(req_json, "{\"url\":\"https://example.org\"}") == 0);
    assert(body_len == 3 && memcmp(body, "abc", 3) == 0);
    const char *meta = "{\"code\":200,\"message\":\"OK\"}";
    *out_resp_json = (char *)malloc(strlen(meta) + 1);
    strcpy(*out_resp_json, meta);
    *out_body = (uint8_t *)malloc(4);
    memcpy(*out_body, "pong", 4);
    *out_body_len = 4;
}

static void host_free(uint8_t *buf, size_t len) {
    (void)len;
    free_calls++;
    free(buf);
}

static char last_topic[64];
static char last_payload[64];
static void host_channel(const char *topic, const char *payload) {
    strncpy(last_topic, topic, sizeof(last_topic) - 1);
    strncpy(last_payload, payload, sizeof(last_payload) - 1);
}

int main(void) {
    ms_bridge_register_net(host_net, host_free);
    ms_bridge_register_channel(host_channel);
    assert(ms_java_bridge_install("mangashelf/host/SourceRuntime", "dispatch") == MS_BRIDGE_OK);
    assert(stub_net_fn != NULL && stub_free_fn != NULL && stub_channel_fn != NULL);

    const char req[] = "{\"url\":\"https://example.org\"}";
    const uint8_t req_body[] = {'a', 'b', 'c'};
    void *resp_meta = NULL;
    void *resp_body = NULL;
    size_t resp_meta_len = 0, resp_body_len = 0;
    assert(stub_net_fn(req, sizeof(req) - 1, req_body, sizeof(req_body),
                       &resp_meta, &resp_meta_len, &resp_body, &resp_body_len) == 0);
    assert(resp_meta != NULL && resp_meta_len == strlen("{\"code\":200,\"message\":\"OK\"}"));
    assert(resp_body != NULL && resp_body_len == 4 && memcmp(resp_body, "pong", 4) == 0);
    stub_free_fn(resp_meta);
    stub_free_fn(resp_body);
    assert(free_calls == 2);

    /* Reject embedded NUL in NativeNet request metadata. */
    const char bad_req[] = {'{', '\0', '}'};
    assert(stub_net_fn(bad_req, sizeof(bad_req), NULL, 0,
                       &resp_meta, &resp_meta_len, &resp_body, &resp_body_len) != 0);

    stub_channel_fn("sync/event", 10, "{\"ok\":1}", 8);
    assert(strcmp(last_topic, "sync/event") == 0);
    assert(strcmp(last_payload, "{\"ok\":1}") == 0);

    ms_java_bridge_uninstall();
    assert(stub_net_fn == NULL && stub_free_fn == NULL && stub_channel_fn == NULL);
    assert(ms_bridge_is_vm_available() == 0);
    puts("PASS: MSJavaBridge NativeNet & NativeChannel wiring verified");
    return 0;
}
