#include <napi/native_api.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <stdint.h>

extern int HMHost(char *value, uintptr_t resolver);
extern int HMTunnel(int fd, char *value);
extern int HMTunState(void);
extern int HMComplete(uint32_t id, int ok, int mounted, const char *reason);
extern void HMOwnerReply(uint32_t id, char *result);

typedef struct {
    uint32_t id;
    char query[];
} OwnerQuery;

static pthread_mutex_t owner_lock = PTHREAD_MUTEX_INITIALIZER;
static napi_threadsafe_function owner_fn;

static void resolve_owner(napi_env env, napi_value fn, void *context, void *data) {
    OwnerQuery *query = data;
    char answer[160] = {0};
    if (env && fn) {
        napi_value arg, receiver, reply;
        size_t length = 0;
        if (napi_get_undefined(env, &receiver) == napi_ok &&
            napi_create_string_utf8(env, query->query, NAPI_AUTO_LENGTH, &arg) == napi_ok &&
            napi_call_function(env, receiver, fn, 1, &arg, &reply) == napi_ok) {
            napi_get_value_string_utf8(env, reply, answer, sizeof(answer), &length);
        }
        bool pending = false;
        if (napi_is_exception_pending(env, &pending) == napi_ok && pending)
            napi_get_and_clear_last_exception(env, &reply);
    }
    HMOwnerReply(query->id, answer);
    free(query);
}

static int submit_owner(uint32_t id, const char *value) {
    size_t n = strlen(value) + 1;
    OwnerQuery *query = malloc(sizeof(OwnerQuery) + n);
    if (!query) return 0;
    query->id = id;
    memcpy(query->query, value, n);
    pthread_mutex_lock(&owner_lock);
    int queued = owner_fn &&
        napi_call_threadsafe_function(owner_fn, query, napi_tsfn_nonblocking) == napi_ok;
    pthread_mutex_unlock(&owner_lock);
    if (!queued) free(query);
    return queued;
}

static void release_owner(void) {
    pthread_mutex_lock(&owner_lock);
    napi_threadsafe_function fn = owner_fn;
    owner_fn = NULL;
    pthread_mutex_unlock(&owner_lock);
    if (fn) napi_release_threadsafe_function(fn, napi_tsfn_abort);
}

extern int HMState(void);
extern char *HMTraffic(int only_proxy);
extern void HMNetwork(int id, char *addresses);
extern void HMStop(void);

static napi_value host(napi_env env, napi_callback_info info) {
    napi_value args[2], result;
    size_t count = 2, n = 0;
    char raw[16384];
    if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok ||
        count != 2 || napi_get_value_string_utf8(env, args[0], raw, sizeof raw, &n) != napi_ok ||
        n >= sizeof raw - 1) {
        napi_throw_type_error(env, NULL, "Invalid host arguments");
        return NULL;
    }
    napi_value name;
    napi_threadsafe_function fn = NULL;
    if (napi_create_string_utf8(env, "HMClashOwner", NAPI_AUTO_LENGTH, &name) == napi_ok &&
        napi_create_threadsafe_function(env, args[1], NULL, name, 128, 1, NULL, NULL,
                                        NULL, resolve_owner, &fn) == napi_ok) {
        napi_unref_threadsafe_function(env, fn);
    }
    int started = HMHost(raw, fn ? (uintptr_t)submit_owner : 0);
    if (started) {
        pthread_mutex_lock(&owner_lock);
        owner_fn = fn;
        pthread_mutex_unlock(&owner_lock);
    } else if (fn) {
        napi_release_threadsafe_function(fn, napi_tsfn_abort);
    }
    napi_get_boolean(env, started != 0, &result);
    return result;
}

static napi_value tunnel(napi_env env, napi_callback_info info) {
    napi_value args[2], result;
    size_t count = 2, n = 0;
    int32_t fd;
    char raw[16384];
    if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok || count != 2 ||
        napi_get_value_int32(env, args[0], &fd) != napi_ok ||
        napi_get_value_string_utf8(env, args[1], raw, sizeof raw, &n) != napi_ok) {
        napi_throw_type_error(env, NULL, "Invalid tunnel arguments");
        return NULL;
    }
    napi_get_boolean(env, HMTunnel(fd, raw) != 0, &result);
    return result;
}

static napi_value tun_state(napi_env env, napi_callback_info info) {
    napi_value result;
    napi_create_int32(env, HMTunState(), &result);
    return result;
}

static napi_value complete(napi_env env, napi_callback_info info) {
    napi_value args[4], result;
    size_t count = 4;
    char reason[96];
    size_t size;
    uint32_t id;
    bool ok, mounted;
    if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok || count != 4 ||
        napi_get_value_string_utf8(env, args[3], reason, sizeof(reason), &size) != napi_ok ||
        napi_get_value_uint32(env, args[0], &id) != napi_ok ||
        napi_get_value_bool(env, args[1], &ok) != napi_ok ||
        napi_get_value_bool(env, args[2], &mounted) != napi_ok) {
        napi_throw_type_error(env, NULL, "Invalid tunnel result");
        return NULL;
    }
    napi_get_boolean(env, HMComplete(id, ok, mounted, reason) != 0, &result);
    return result;
}

static napi_value network(napi_env env, napi_callback_info info) {
    napi_value args[2], result;
    int32_t id;
    char addresses[4096];
    size_t count = 2, size = 0;
    if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok ||
        count != 2 || napi_get_value_int32(env, args[0], &id) != napi_ok || id < 0 ||
        napi_get_value_string_utf8(env, args[1], NULL, 0, &size) != napi_ok || size >= sizeof(addresses) ||
        napi_get_value_string_utf8(env, args[1], addresses, sizeof(addresses), &size) != napi_ok) {
        napi_throw_type_error(env, NULL, "Invalid network update");
        return NULL;
    }
    HMNetwork(id, addresses);
    napi_get_undefined(env, &result);
    return result;
}

static napi_value state(napi_env env, napi_callback_info info) {
    napi_value value;
    napi_create_int32(env, HMState(), &value);
    return value;
}

static napi_value traffic(napi_env env, napi_callback_info info) {
    napi_value arg, result;
    size_t count = 1;
    bool only_proxy;
    if (napi_get_cb_info(env, info, &count, &arg, NULL, NULL) != napi_ok ||
        count != 1 || napi_get_value_bool(env, arg, &only_proxy) != napi_ok) {
        napi_throw_type_error(env, NULL, "Expected traffic filter");
        return NULL;
    }
    char *value = HMTraffic(only_proxy);
    napi_status status = napi_create_string_utf8(env, value, NAPI_AUTO_LENGTH, &result);
    free(value);
    return status == napi_ok ? result : NULL;
}

static napi_value stop(napi_env env, napi_callback_info info) {
    napi_value value;
    release_owner();
    HMStop();
    napi_get_undefined(env, &value);
    return value;
}

static napi_value init(napi_env env, napi_value exports) {
    napi_property_descriptor props[] = {
        {"traffic", NULL, traffic, NULL, NULL, NULL, napi_default, NULL},
        {"host", NULL, host, NULL, NULL, NULL, napi_default, NULL},
        {"tunnel", NULL, tunnel, NULL, NULL, NULL, napi_default, NULL},
        {"tunState", NULL, tun_state, NULL, NULL, NULL, napi_default, NULL},
        {"complete", NULL, complete, NULL, NULL, NULL, napi_default, NULL},
        {"network", NULL, network, NULL, NULL, NULL, napi_default, NULL},
        {"state", NULL, state, NULL, NULL, NULL, napi_default, NULL},
        {"stop", NULL, stop, NULL, NULL, NULL, napi_default, NULL}
    };
    napi_define_properties(env, exports, sizeof(props) / sizeof(props[0]), props);
    return exports;
}

static napi_module module = {
    .nm_version = 1, .nm_register_func = init, .nm_modname = "hmvpn"
};

__attribute__((constructor)) static void register_module(void) {
    napi_module_register(&module);
}
