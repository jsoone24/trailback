#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE /* dladdr */
#endif
#include "conort.h"
#if defined(__linux__) || defined(_WIN32)
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "onnxruntime/onnxruntime_c_api.h"
#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#include <unistd.h>
#include <pthread.h>
#if defined(__linux__)
#include <sys/resource.h>
#include <sys/syscall.h>
#endif
#endif

/// The oldest C API this code needs; newer runtimes still serve it.
#define CONORT_API_VERSION 17
/// The oldest runtime that reads the models we ship (ONNX IR version 10).
#define CONORT_MIN_MINOR 20

// The runtime's worker threads run below normal priority, as the Mac's feature extraction runs at .utility: reading
// photos goes on beside the person's own work. Windows: below normal; Linux: nice 10; Mac: utility quality of service.
typedef struct {
    OrtThreadWorkerFn run;
    void *param;
#if defined(_WIN32)
    HANDLE thread;
#else
    pthread_t thread;
#endif
} conort_worker;

#if defined(_WIN32)
static DWORD WINAPI conort_worker_main(LPVOID raw) {
    conort_worker *worker = raw;
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
    worker->run(worker->param);
    return 0;
}
#else
static void *conort_worker_main(void *raw) {
    conort_worker *worker = raw;
#if defined(__APPLE__)
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
#elif defined(__linux__)
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);   // this thread only
#endif
    worker->run(worker->param);
    return NULL;
}
#endif

static OrtCustomThreadHandle conort_create_thread(void *options, OrtThreadWorkerFn run, void *param) {
    (void)options;
    conort_worker *worker = calloc(1, sizeof *worker);
    if (!worker) return NULL;
    worker->run = run; worker->param = param;
#if defined(_WIN32)
    worker->thread = CreateThread(NULL, 0, conort_worker_main, worker, 0, NULL);
    if (!worker->thread) { free(worker); return NULL; }
#else
    if (pthread_create(&worker->thread, NULL, conort_worker_main, worker) != 0) { free(worker); return NULL; }
#endif
    return (OrtCustomThreadHandle)worker;
}

static void conort_join_thread(OrtCustomThreadHandle handle) {
    conort_worker *worker = (conort_worker *)handle;
    if (!worker) return;
#if defined(_WIN32)
    WaitForSingleObject(worker->thread, INFINITE); CloseHandle(worker->thread);
#else
    pthread_join(worker->thread, NULL);
#endif
    free(worker);
}

struct conort_model {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
    char *input;
    char *output;
};

static void say(char *error, int size, const char *text) {
    if (error && size > 0) { snprintf(error, (size_t)size, "%s", text); }
}

static int failed(const OrtApi *api, OrtStatus *status, char *error, int size) {
    if (!status) return 0;
    say(error, size, api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return 1;
}

static const OrtApi *load_api(const char *library_path, char *error, int size) {
    typedef const OrtApiBase *(ORT_API_CALL *GetBase)(void);
    GetBase get = NULL;
#if defined(_WIN32)
    HMODULE module = NULL;
    if (library_path) {
        wchar_t wide[1024];
        // By full path, with that folder searched for its own dependencies.
        if (MultiByteToWideChar(CP_UTF8, 0, library_path, -1, wide, 1024) > 0) module = LoadLibraryExW(wide, NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
    } else {
        module = LoadLibraryW(L"onnxruntime.dll");
    }
    if (module) get = (GetBase)GetProcAddress(module, "OrtGetApiBase");
#else
    void *module = dlopen(library_path ? library_path : "libonnxruntime.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!module && !library_path) module = dlopen("libonnxruntime.so", RTLD_NOW | RTLD_LOCAL);
    if (module) get = (GetBase)dlsym(module, "OrtGetApiBase");
#endif
    if (!get) { say(error, size, "ONNX Runtime library not found"); return NULL; }
    // Where the runtime really came from, for the message when it is too old.
    char found[1024] = "";
#if defined(_WIN32)
    wchar_t where[1024];
    if (GetModuleFileNameW(module, where, 1024) > 0)
        WideCharToMultiByte(CP_UTF8, 0, where, -1, found, (int)sizeof found, NULL, NULL);
#else
    Dl_info info;
    if (dladdr((void *)get, &info) && info.dli_fname) snprintf(found, sizeof found, "%s", info.dli_fname);
#endif
    const OrtApiBase *base = get();
    // Models exported today need a runtime from 1.20 on (ONNX IR version 10); Windows ML's copy in
    // System32 is older and would only fail later, on the model.
    const char *version = base->GetVersionString ? base->GetVersionString() : "?";
    int major = 0, minor = 0;
    if (sscanf(version, "%d.%d", &major, &minor) != 2 || major < 1 || (major == 1 && minor < CONORT_MIN_MINOR)) {
        if (error && size > 0) snprintf(error, (size_t)size, "ONNX Runtime %s from %s is older than 1.%d", version,
                                        found[0] ? found : (library_path ? library_path : "the system search path"), CONORT_MIN_MINOR);
        return NULL;
    }
    const OrtApi *api = base->GetApi(CONORT_API_VERSION);
    if (!api) say(error, size, "ONNX Runtime too old");
    return api;
}

conort_model *conort_open(const char *library_path, const char *model_path, char *error, int error_size) {
    const OrtApi *api = load_api(library_path, error, error_size);
    if (!api) return NULL;
    conort_model *model = calloc(1, sizeof *model);
    if (!model) return NULL;
    model->api = api;
    OrtSessionOptions *options = NULL;
    OrtAllocator *allocator = NULL;
    // ONNX Runtime 1.2x carries Microsoft telemetry (its Linux build keeps a device id file under $XDG_CACHE_HOME or ~/.cache/Microsoft).
    // This app sends nothing of the person's, and leaves no id file in their home: while the environment is made, the cache folder
    // points at a place that cannot be written (the id then stays in memory), and the events are switched off at once.
#ifndef _WIN32
    const char *saved_cache = getenv("XDG_CACHE_HOME");
    char *kept_cache = saved_cache ? strdup(saved_cache) : NULL;
    setenv("XDG_CACHE_HOME", "/nonexistent/trailback-no-cache", 1);
#endif
    // Windows: ONNX Runtime also reads this variable when the environment is made (Linux sets it first thing in trailbackd's main,
    // before other threads exist). A value the person set is kept.
#ifdef _WIN32
    if (!getenv("ORT_DISABLE_TELEMETRY")) _putenv_s("ORT_DISABLE_TELEMETRY", "1");
#endif
    OrtStatus *created = api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "trailback", &model->env);
#ifndef _WIN32
    if (kept_cache) { setenv("XDG_CACHE_HOME", kept_cache, 1); free(kept_cache); } else unsetenv("XDG_CACHE_HOME");
#endif
    if (!created && model->env) api->DisableTelemetryEvents(model->env);
    if (failed(api, created, error, error_size)) goto fail;
    if (failed(api, api->CreateSessionOptions(&options), error, error_size)) goto fail;
    if (failed(api, api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL), error, error_size)) goto fail;
    // Reading photos runs beside the person's own work: use half the cores (1 to 4), not every one as ORT does by default.
    // TRAILBACK_ORT_THREADS sets the number by hand.
    {
        int threads = 0;
        const char *given = getenv("TRAILBACK_ORT_THREADS");
        if (given && atoi(given) > 0) threads = atoi(given);
        else {
#if defined(_WIN32)
            SYSTEM_INFO info; GetSystemInfo(&info); threads = (int)info.dwNumberOfProcessors / 2;
#else
            threads = (int)sysconf(_SC_NPROCESSORS_ONLN) / 2;
#endif
            if (threads < 1) threads = 1;
            if (threads > 4) threads = 4;
        }
        if (failed(api, api->SetIntraOpNumThreads(options, threads), error, error_size)) goto fail;
        if (!getenv("TRAILBACK_ORT_NORMAL_PRIORITY")) {
            if (failed(api, api->SessionOptionsSetCustomCreateThreadFn(options, conort_create_thread), error, error_size)) goto fail;
            if (failed(api, api->SessionOptionsSetCustomJoinThreadFn(options, conort_join_thread), error, error_size)) goto fail;
        }
    }
#if defined(_WIN32)
    wchar_t path[4096];
    if (MultiByteToWideChar(CP_UTF8, 0, model_path, -1, path, 4096) <= 0) { say(error, error_size, "model path"); goto fail; }
    if (failed(api, api->CreateSession(model->env, path, options, &model->session), error, error_size)) goto fail;
#else
    if (failed(api, api->CreateSession(model->env, model_path, options, &model->session), error, error_size)) goto fail;
#endif
    api->ReleaseSessionOptions(options);
    options = NULL;
    if (failed(api, api->GetAllocatorWithDefaultOptions(&allocator), error, error_size)) goto fail;
    char *name = NULL;
    if (failed(api, api->SessionGetInputName(model->session, 0, allocator, &name), error, error_size)) goto fail;
    model->input = strdup(name);
    api->AllocatorFree(allocator, name);
    // The image's vector: a pooled output when the model has one, else the first output.
    size_t count = 0;
    if (failed(api, api->SessionGetOutputCount(model->session, &count), error, error_size) || count == 0) goto fail;
    static const char *preferred[] = {"pooler_output", "image_embeds", "embeddings"};
    for (size_t pass = 0; pass < 4 && !model->output; pass++) {
        for (size_t i = 0; i < count && !model->output; i++) {
            if (failed(api, api->SessionGetOutputName(model->session, i, allocator, &name), error, error_size)) goto fail;
            if (pass == 3 ? i == 0 : strcmp(name, preferred[pass]) == 0) model->output = strdup(name);
            api->AllocatorFree(allocator, name);
        }
    }
    if (failed(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &model->memory), error, error_size)) goto fail;
    return model;
fail:
    if (options) api->ReleaseSessionOptions(options);
    conort_close(model);
    return NULL;
}

int conort_embed(conort_model *model, const float *pixels, int height, int width, float *out, int out_size) {
    if (!model || !pixels || height <= 0 || width <= 0) return -1;
    const OrtApi *api = model->api;
    int64_t shape[4] = {1, 3, height, width};
    size_t bytes = (size_t)3 * (size_t)height * (size_t)width * sizeof(float);
    OrtValue *input = NULL, *output = NULL;
    OrtTensorTypeAndShapeInfo *info = NULL;
    int result = -1;
    if (failed(api, api->CreateTensorWithDataAsOrtValue(model->memory, (void *)pixels, bytes, shape, 4,
                                                        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &input), NULL, 0)) goto done;
    const char *inputs[1] = {model->input}, *outputs[1] = {model->output};
    if (failed(api, api->Run(model->session, NULL, inputs, (const OrtValue *const *)&input, 1, outputs, 1, &output), NULL, 0)) goto done;
    if (failed(api, api->GetTensorTypeAndShape(output, &info), NULL, 0)) goto done;
    size_t rank = 0;
    if (failed(api, api->GetDimensionsCount(info, &rank), NULL, 0) || rank < 2 || rank > 3) goto done;
    int64_t dims[3] = {0, 0, 0};
    if (failed(api, api->GetDimensions(info, dims, rank), NULL, 0)) goto done;
    int64_t length = dims[rank - 1];
    if (length <= 0 || length > out_size) goto done;
    float *data = NULL;
    if (failed(api, api->GetTensorMutableData(output, (void **)&data), NULL, 0)) goto done;
    memcpy(out, data, (size_t)length * sizeof(float));  // batch 0, token 0 when there are tokens
    result = (int)length;
done:
    if (info) api->ReleaseTensorTypeAndShapeInfo(info);
    if (output) api->ReleaseValue(output);
    if (input) api->ReleaseValue(input);
    return result;
}

void conort_close(conort_model *model) {
    if (!model) return;
    const OrtApi *api = model->api;
    if (model->memory) api->ReleaseMemoryInfo(model->memory);
    if (model->session) api->ReleaseSession(model->session);
    if (model->env) api->ReleaseEnv(model->env);
    free(model->input);
    free(model->output);
    free(model);
}
#endif
