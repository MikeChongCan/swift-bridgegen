// A generic Node-API addon for all libraries of swift-bridgegen. Users write and generate no C code.
// It loads the Swift library and calls its C functions. The ABI is in docs/abi.md.

#include <node_api.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#define MAX_PARAMETERS 32
#define BLOCK_HEADER 8

typedef int8_t (*signal_fn)(int64_t, void *);
typedef uint8_t *(*callback_fn)(int64_t, int64_t, const uint8_t *, int64_t);

typedef struct {
  void *handle;
  void *session;
  napi_env env;
  napi_threadsafe_function signal;
  napi_ref on_callback;

  uint64_t (*interface_hash)(void);
  void *(*open)(signal_fn, int64_t, callback_fn);
  void (*close)(void *);
  uint8_t *(*drain)(void *);
  void (*cancel)(void *, int64_t);
  void (*credit)(void *, int64_t, int64_t);
  bool (*reply)(void *, int64_t, const uint8_t *, int64_t);
  uint8_t *(*alloc)(int64_t);
  void (*free_block)(uint8_t *);
  void (*retain)(void *);
  void (*release)(void *);
  int64_t (*debug_count)(int32_t);
} library_t;

typedef struct {
  library_t *library;
  void *symbol;
  bool is_method;
  size_t count;
  char parameters[MAX_PARAMETERS];
  char result;
} function_t;

// Errors

static napi_value fail(napi_env env, const char *message) {
  bool pending = false;
  napi_is_exception_pending(env, &pending);
  if (!pending) napi_throw_error(env, NULL, message);
  return NULL;
}

#define CHECK(call)                                                \
  do {                                                             \
    if ((call) != napi_ok) return fail(env, "swift-bridgegen: " #call); \
  } while (0)

// Loading

static void *load_library(const char *path, char *message, size_t size) {
#ifdef _WIN32
  wchar_t wide[32768];
  if (MultiByteToWideChar(CP_UTF8, 0, path, -1, wide, 32768) == 0) {
    snprintf(message, size, "the path of the library is not valid");
    return NULL;
  }
  // The Swift runtime DLLs can be next to the library, not next to node.exe.
  HMODULE module = LoadLibraryExW(wide, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
  if (!module) snprintf(message, size, "cannot load %s: Windows error %lu", path, GetLastError());
  return module;
#else
  void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!handle) snprintf(message, size, "%s", dlerror());
  return handle;
#endif
}

static void *find_symbol(void *handle, const char *name) {
#ifdef _WIN32
  return (void *)GetProcAddress((HMODULE)handle, name);
#else
  return dlsym(handle, name);
#endif
}

// Values

static bool get_library(napi_env env, napi_value value, library_t **library) {
  return napi_get_value_external(env, value, (void **)library) == napi_ok;
}

static bool get_bytes(napi_env env, napi_value value, const uint8_t **data, int64_t *length) {
  napi_typedarray_type type;
  size_t count;
  void *pointer;
  if (napi_get_typedarray_info(env, value, &type, &count, &pointer, NULL, NULL) != napi_ok) return false;
  if (type != napi_uint8_array) return false;
  *data = count > 0 ? pointer : NULL;
  *length = (int64_t)count;
  return true;
}

static bool make_bytes(napi_env env, const uint8_t *data, size_t length, napi_value *result) {
  void *target;
  napi_value buffer;
  if (napi_create_arraybuffer(env, length, &target, &buffer) != napi_ok) return false;
  if (length > 0) memcpy(target, data, length);
  return napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, result) == napi_ok;
}

static napi_value take_block(napi_env env, library_t *library, uint8_t *block) {
  uint64_t length;
  memcpy(&length, block, sizeof length);
  napi_value result;
  bool ok = make_bytes(env, block + BLOCK_HEADER, (size_t)length, &result);
  library->free_block(block);
  return ok ? result : fail(env, "swift-bridgegen: cannot make a Uint8Array");
}

static bool to_slot(napi_env env, napi_value value, char type, uint64_t *slot) {
  int64_t integer = 0;
  switch (type) {
    case 'b': {
      bool flag = false;
      if (napi_get_value_bool(env, value, &flag) != napi_ok) return false;
      *slot = flag;
      return true;
    }
    case 'f': case 'd': {
      double number;
      if (napi_get_value_double(env, value, &number) != napi_ok) return false;
      if (type == 'd') {
        memcpy(slot, &number, sizeof number);
      } else {
        float small = (float)number;
        uint32_t bits;
        memcpy(&bits, &small, sizeof bits);
        *slot = bits;
      }
      return true;
    }
    case 'l': {
      bool lossless = false;
      if (napi_get_value_bigint_int64(env, value, &integer, &lossless) != napi_ok || !lossless) return false;
      break;
    }
    // The generated code already checked the range.
    default:
      if (napi_get_value_int64(env, value, &integer) != napi_ok) return false;
  }
  *slot = (uint64_t)integer;
  return true;
}

static napi_status from_slot(napi_env env, uint64_t slot, char type, napi_value *result) {
  switch (type) {
    case 'b': return napi_get_boolean(env, slot != 0, result);
    case 'i': return napi_create_int32(env, (int32_t)slot, result);
    case 'u': return napi_create_uint32(env, (uint32_t)slot, result);
    case 'n': case 'l': return napi_create_bigint_int64(env, (int64_t)slot, result);
    case 'd': {
      double number;
      memcpy(&number, &slot, sizeof number);
      return napi_create_double(env, number, result);
    }
    case 'f': {
      uint32_t bits = (uint32_t)slot;
      float number;
      memcpy(&number, &bits, sizeof number);
      return napi_create_double(env, number, result);
    }
    default: return napi_get_undefined(env, result);
  }
}

// Exported functions of the user

typedef uint8_t *(*sync_fn)(void *, const uint8_t *, int64_t);
typedef uint8_t *(*sync_method_fn)(void *, void *, const uint8_t *, int64_t);
typedef void (*async_fn)(void *, int64_t, const uint8_t *, int64_t);
typedef void (*async_method_fn)(void *, int64_t, void *, const uint8_t *, int64_t);
typedef uint64_t (*slots_fn)(const uint64_t *);

static napi_value call_direct(napi_env env, napi_callback_info info) {
  function_t *function;
  size_t count = MAX_PARAMETERS;
  napi_value values[MAX_PARAMETERS];
  uint64_t slots[MAX_PARAMETERS];
  CHECK(napi_get_cb_info(env, info, &count, values, NULL, (void **)&function));
  if (count != function->count) return fail(env, "swift-bridgegen: wrong number of arguments");
  for (size_t i = 0; i < count; i++) {
    if (!to_slot(env, values[i], function->parameters[i], &slots[i])) {
      return fail(env, "swift-bridgegen: wrong type of argument");
    }
  }
  napi_value result;
  CHECK(from_slot(env, ((slots_fn)function->symbol)(slots), function->result, &result));
  return result;
}

static napi_value call_sync(napi_env env, napi_callback_info info) {
  function_t *function;
  size_t count = 2;
  napi_value values[2];
  int64_t object, length;
  const uint8_t *data;
  CHECK(napi_get_cb_info(env, info, &count, values, NULL, (void **)&function));
  CHECK(napi_get_value_int64(env, values[0], &object));
  if (!get_bytes(env, values[1], &data, &length)) return fail(env, "swift-bridgegen: expected a Uint8Array");
  library_t *library = function->library;
  if (!library->session) return fail(env, "swift-bridgegen: the library is closed");
  uint8_t *block = function->is_method
    ? ((sync_method_fn)function->symbol)(library->session, (void *)(intptr_t)object, data, length)
    : ((sync_fn)function->symbol)(library->session, data, length);
  return take_block(env, library, block);
}

static napi_value call_async(napi_env env, napi_callback_info info) {
  function_t *function;
  size_t count = 3;
  napi_value values[3];
  int64_t call, object, length;
  const uint8_t *data;
  CHECK(napi_get_cb_info(env, info, &count, values, NULL, (void **)&function));
  CHECK(napi_get_value_int64(env, values[0], &call));
  CHECK(napi_get_value_int64(env, values[1], &object));
  if (!get_bytes(env, values[2], &data, &length)) return fail(env, "swift-bridgegen: expected a Uint8Array");
  library_t *library = function->library;
  if (!library->session) return fail(env, "swift-bridgegen: the library is closed");
  if (function->is_method) {
    ((async_method_fn)function->symbol)(library->session, call, (void *)(intptr_t)object, data, length);
  } else {
    ((async_fn)function->symbol)(library->session, call, data, length);
  }
  return NULL;
}

static void free_function(napi_env env, void *data, void *hint) {
  (void)env;
  (void)hint;
  free(data);
}

/// Makes a JavaScript function for a C function. `extra` arguments follow the library and the name.
static napi_value bind_function(napi_env env, napi_callback_info info, napi_callback callback, bool is_direct) {
  size_t count = 4;
  napi_value values[4];
  library_t *library;
  char name[1024];
  size_t length;
  CHECK(napi_get_cb_info(env, info, &count, values, NULL, NULL));
  if (!get_library(env, values[0], &library)) return fail(env, "swift-bridgegen: expected a library");
  CHECK(napi_get_value_string_utf8(env, values[1], name, sizeof name - 8, &length));
  function_t *function = calloc(1, sizeof *function);
  if (!function) return fail(env, "swift-bridgegen: no memory");
  function->library = library;
  napi_status status;
  if (is_direct) {
    char result[2] = "";
    // One more byte, so that a list that is too long is an error and not cut.
    char parameters[MAX_PARAMETERS + 2];
    strcat(name, "__slots");
    status = napi_get_value_string_utf8(env, values[2], parameters, sizeof parameters, &function->count);
    if (status == napi_ok) status = napi_get_value_string_utf8(env, values[3], result, sizeof result, &length);
    if (status == napi_ok && function->count > MAX_PARAMETERS) status = napi_invalid_arg;
    if (status == napi_ok) memcpy(function->parameters, parameters, function->count);
    function->result = result[0];
  } else {
    status = napi_get_value_bool(env, values[2], &function->is_method);
  }
  function->symbol = find_symbol(library->handle, name);
  napi_value result;
  if (status == napi_ok && function->symbol) {
    status = napi_create_function(env, name, NAPI_AUTO_LENGTH, callback, function, &result);
    if (status == napi_ok) status = napi_add_finalizer(env, result, function, free_function, NULL, NULL);
    if (status == napi_ok) return result;
  }
  char message[1200];
  snprintf(message, sizeof message, "swift-bridgegen: cannot bind %s%s", name, function->symbol ? "" : ": no such symbol");
  free(function);
  return fail(env, message);
}

static napi_value bind_direct(napi_env env, napi_callback_info info) { return bind_function(env, info, call_direct, true); }
static napi_value bind_sync(napi_env env, napi_callback_info info) { return bind_function(env, info, call_sync, false); }
static napi_value bind_async(napi_env env, napi_callback_info info) { return bind_function(env, info, call_async, false); }

// Calls from Swift

/// Runs on any thread, while Swift holds a lock.
static int8_t on_signal(int64_t context, void *zeros) {
  (void)zeros;
  library_t *library = (library_t *)(intptr_t)context;
  napi_call_threadsafe_function(library->signal, NULL, napi_tsfn_nonblocking);
  return 1;
}

/// Runs on the JavaScript thread, inside `call_sync`.
static uint8_t *on_callback(int64_t context, int64_t id, const uint8_t *data, int64_t length) {
  library_t *library = (library_t *)(intptr_t)context;
  napi_env env = library->env;
  napi_handle_scope scope;
  if (napi_open_handle_scope(env, &scope) != napi_ok) return NULL;
  uint8_t *block = NULL;
  napi_value receiver, function, reply, arguments[2];
  const uint8_t *bytes;
  int64_t count;
  if (napi_get_undefined(env, &receiver) == napi_ok
      && napi_get_reference_value(env, library->on_callback, &function) == napi_ok
      && napi_create_int64(env, id, &arguments[0]) == napi_ok
      && make_bytes(env, data, (size_t)length, &arguments[1])
      && napi_call_function(env, receiver, function, 2, arguments, &reply) == napi_ok
      && get_bytes(env, reply, &bytes, &count)) {
    block = library->alloc(count);
    if (count > 0) memcpy(block + BLOCK_HEADER, bytes, (size_t)count);
  } else {
    // The runtime catches all errors of the user, so this is only for a runtime that stops. Swift gets an error.
    napi_value ignored;
    napi_get_and_clear_last_exception(env, &ignored);
  }
  napi_close_handle_scope(env, scope);
  return block;
}

// Session

static void close_session(library_t *library) {
  if (!library->session) return;
  void *session = library->session;
  library->session = NULL;
  library->close(session);
  // Swift does not signal after `close`, so nothing uses the function now.
  napi_release_threadsafe_function(library->signal, napi_tsfn_abort);
}

/// The JavaScript context ends (process or worker).
static void on_exit_environment(void *data) { close_session(data); }

static napi_value lib_open(napi_env env, napi_callback_info info) {
  size_t count = 3;
  napi_value values[3], name;
  library_t *library;
  CHECK(napi_get_cb_info(env, info, &count, values, NULL, NULL));
  if (!get_library(env, values[0], &library)) return fail(env, "swift-bridgegen: expected a library");
  if (library->session) return fail(env, "swift-bridgegen: the library is already open");
  CHECK(napi_create_string_utf8(env, "swift-bridgegen", NAPI_AUTO_LENGTH, &name));
  CHECK(napi_create_threadsafe_function(
    env, values[1], NULL, name, 0, 1, NULL, NULL, NULL, NULL, &library->signal));
  // The runtime decides how long the process lives.
  CHECK(napi_unref_threadsafe_function(env, library->signal));
  CHECK(napi_create_reference(env, values[2], 1, &library->on_callback));
  library->env = env;
  library->session = library->open(on_signal, (int64_t)(intptr_t)library, on_callback);
  // Hooks run in reverse order, so this runs before the one of the thread-safe function.
  CHECK(napi_add_env_cleanup_hook(env, on_exit_environment, library));
  return NULL;
}

#define LIBRARY_ARGUMENTS(total)                                                                      \
  size_t count = total;                                                                               \
  napi_value values[total];                                                                           \
  library_t *library;                                                                                 \
  CHECK(napi_get_cb_info(env, info, &count, values, NULL, NULL));                                     \
  if (!get_library(env, values[0], &library)) return fail(env, "swift-bridgegen: expected a library")

#define NEED_SESSION() \
  if (!library->session) return fail(env, "swift-bridgegen: the library is closed")

static napi_value lib_close(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(1);
  if (!library->session) return NULL;
  close_session(library);
  CHECK(napi_remove_env_cleanup_hook(env, on_exit_environment, library));
  CHECK(napi_delete_reference(env, library->on_callback));
  return NULL;
}

static napi_value lib_interface_hash(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(1);
  napi_value result;
  CHECK(napi_create_bigint_uint64(env, library->interface_hash(), &result));
  return result;
}

static napi_value lib_drain(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(1);
  NEED_SESSION();
  uint8_t *block = library->drain(library->session);
  if (block) return take_block(env, library, block);
  napi_value result;
  CHECK(napi_get_null(env, &result));
  return result;
}

static napi_value lib_cancel(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(2);
  NEED_SESSION();
  int64_t call;
  CHECK(napi_get_value_int64(env, values[1], &call));
  library->cancel(library->session, call);
  return NULL;
}

static napi_value lib_credit(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(3);
  NEED_SESSION();
  int64_t call, credit;
  CHECK(napi_get_value_int64(env, values[1], &call));
  CHECK(napi_get_value_int64(env, values[2], &credit));
  library->credit(library->session, call, credit);
  return NULL;
}

static napi_value lib_reply(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(3);
  NEED_SESSION();
  int64_t request, length;
  const uint8_t *data;
  CHECK(napi_get_value_int64(env, values[1], &request));
  if (!get_bytes(env, values[2], &data, &length)) return fail(env, "swift-bridgegen: expected a Uint8Array");
  napi_value result;
  CHECK(napi_get_boolean(env, library->reply(library->session, request, data, length), &result));
  return result;
}

static napi_value lib_retain(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(2);
  int64_t object;
  CHECK(napi_get_value_int64(env, values[1], &object));
  library->retain((void *)(intptr_t)object);
  return NULL;
}

static napi_value lib_release(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(2);
  int64_t object;
  CHECK(napi_get_value_int64(env, values[1], &object));
  library->release((void *)(intptr_t)object);
  return NULL;
}

static napi_value lib_debug_count(napi_env env, napi_callback_info info) {
  LIBRARY_ARGUMENTS(2);
  int32_t kind;
  napi_value result;
  CHECK(napi_get_value_int32(env, values[1], &kind));
  CHECK(napi_create_int64(env, library->debug_count(kind), &result));
  return result;
}

static napi_value lib_load(napi_env env, napi_callback_info info) {
  size_t count = 2;
  napi_value values[2], result;
  char prefix[512], name[600], message[1024] = "swift-bridgegen: cannot load the library";
  size_t length;
  CHECK(napi_get_cb_info(env, info, &count, values, NULL, NULL));
  CHECK(napi_get_value_string_utf8(env, values[0], NULL, 0, &length));
  char *path = malloc(length + 1);
  if (!path) return fail(env, "swift-bridgegen: no memory");
  napi_get_value_string_utf8(env, values[0], path, length + 1, &length);
  void *handle = load_library(path, message, sizeof message);
  free(path);
  if (!handle) return fail(env, message);
  CHECK(napi_get_value_string_utf8(env, values[1], prefix, sizeof prefix, &length));

  // It stays until the process ends, like the library: the Swift runtime cannot be unloaded.
  library_t *library = calloc(1, sizeof *library);
  if (!library) return fail(env, "swift-bridgegen: no memory");
  library->handle = handle;
  struct { const char *name; void **target; } symbols[] = {
    {"interface_hash", (void **)&library->interface_hash}, {"open", (void **)&library->open},
    {"close", (void **)&library->close}, {"drain", (void **)&library->drain},
    {"cancel", (void **)&library->cancel}, {"credit", (void **)&library->credit},
    {"reply", (void **)&library->reply}, {"alloc", (void **)&library->alloc},
    {"free", (void **)&library->free_block}, {"retain", (void **)&library->retain},
    {"release", (void **)&library->release}, {"debug_count", (void **)&library->debug_count},
  };
  for (size_t i = 0; i < sizeof symbols / sizeof *symbols; i++) {
    snprintf(name, sizeof name, "%s%s", prefix, symbols[i].name);
    *symbols[i].target = find_symbol(handle, name);
    if (!*symbols[i].target) {
      snprintf(message, sizeof message, "swift-bridgegen: the library has no function %s", name);
      free(library);
      return fail(env, message);
    }
  }
  CHECK(napi_create_external(env, library, NULL, NULL, &result));
  return result;
}

NAPI_MODULE_INIT() {
  const struct { const char *name; napi_callback callback; } functions[] = {
    {"load", lib_load}, {"bindDirect", bind_direct}, {"bindSync", bind_sync}, {"bindAsync", bind_async},
    {"interfaceHash", lib_interface_hash}, {"open", lib_open}, {"close", lib_close}, {"drain", lib_drain},
    {"cancel", lib_cancel}, {"credit", lib_credit}, {"reply", lib_reply}, {"retain", lib_retain},
    {"release", lib_release}, {"debugCount", lib_debug_count},
  };
  for (size_t i = 0; i < sizeof functions / sizeof *functions; i++) {
    napi_value function;
    CHECK(napi_create_function(env, functions[i].name, NAPI_AUTO_LENGTH, functions[i].callback, NULL, &function));
    CHECK(napi_set_named_property(env, exports, functions[i].name, function));
  }
  return exports;
}
