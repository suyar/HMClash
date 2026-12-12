#include <napi/native_api.h>
#include <stdlib.h>

extern int HMStart(int fd, char *value);
extern int HMState(void);
extern void HMStop(void);

static napi_value start(napi_env env, napi_callback_info info) {
    napi_value args[2], result;
    size_t count = 2, n = 0;
    int32_t fd;
    if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok ||
        count != 2 || napi_get_value_int32(env, args[0], &fd) != napi_ok || fd < 0 ||
        napi_get_value_string_utf8(env, args[1], NULL, 0, &n) != napi_ok || n > 16 * 1024 * 1024) {
        napi_throw_type_error(env, NULL, "Invalid tunnel arguments");
        return NULL;
    }
    char *raw = malloc(n + 1);
    if (!raw || napi_get_value_string_utf8(env, args[1], raw, n + 1, &n) != napi_ok) {
        free(raw);
        napi_throw_error(env, NULL, "Tunnel options unavailable");
        return NULL;
    }
    int started = HMStart(fd, raw);
    free(raw);
    napi_get_boolean(env, started != 0, &result);
    return result;
}

static napi_value state(napi_env env, napi_callback_info info) {
    napi_value value;
    napi_create_int32(env, HMState(), &value);
    return value;
}

static napi_value stop(napi_env env, napi_callback_info info) {
    napi_value value;
    HMStop();
    napi_get_undefined(env, &value);
    return value;
}

static napi_value init(napi_env env, napi_value exports) {
    napi_property_descriptor props[] = {
        {"start", NULL, start, NULL, NULL, NULL, napi_default, NULL},
        {"state", NULL, state, NULL, NULL, NULL, napi_default, NULL},
        {"stop", NULL, stop, NULL, NULL, NULL, napi_default, NULL}
    };
    napi_define_properties(env, exports, 3, props);
    return exports;
}

static napi_module module = {
    .nm_version = 1, .nm_register_func = init, .nm_modname = "hmvpn"
};

__attribute__((constructor)) static void register_module(void) {
    napi_module_register(&module);
}
