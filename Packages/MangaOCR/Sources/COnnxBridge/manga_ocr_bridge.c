//
//  manga_ocr_bridge.c
//  MangaOCR
//
//  추가(2026-12): ONNX Runtime C API 를 Swift 에서 쓰기 쉽게 감싼 것.
//

#include "manga_ocr_bridge.h"
#include "onnxruntime_c_api.h"

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

struct MangaOCRSession {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
};

/// 오류면 이유를 옮겨 적고 true.
static bool failed(const OrtApi *api, OrtStatus *status, char *error, size_t errorSize) {
    if (status == NULL) return false;
    snprintf(error, errorSize, "%s", api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return true;
}

MangaOCRSession *manga_ocr_create(const char *modelPath, int threads, char *error, size_t errorSize) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (api == NULL) {
        snprintf(error, errorSize, "ONNX Runtime API version mismatch");
        return NULL;
    }
    MangaOCRSession *result = calloc(1, sizeof(MangaOCRSession));
    if (result == NULL) {
        snprintf(error, errorSize, "out of memory");
        return NULL;
    }
    result->api = api;

    OrtSessionOptions *options = NULL;
    bool isFailed =
        failed(api, api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "MangaOCR", &result->env), error, errorSize)
        || failed(api, api->DisableTelemetryEvents(result->env), error, errorSize)
        || failed(api, api->CreateSessionOptions(&options), error, errorSize)
        || failed(api, api->SetIntraOpNumThreads(options, threads), error, errorSize)
        || failed(api, api->SetInterOpNumThreads(options, 1), error, errorSize)
        || failed(api, api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL), error, errorSize)
        || failed(api, api->CreateSession(result->env, modelPath, options, &result->session), error, errorSize)
        || failed(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &result->memory), error, errorSize);
    if (options != NULL) api->ReleaseSessionOptions(options);
    if (isFailed) {
        manga_ocr_destroy(result);
        return NULL;
    }
    return result;
}

/// 텐서의 첫 번째 크기.
static bool firstDimension(const OrtApi *api, const OrtValue *value, int64_t *count, char *error, size_t errorSize) {
    OrtTensorTypeAndShapeInfo *info = NULL;
    if (failed(api, api->GetTensorTypeAndShape(value, &info), error, errorSize)) return false;
    size_t rank = 0;
    int64_t dimensions[4] = {0, 0, 0, 0};
    bool isFailed = failed(api, api->GetDimensionsCount(info, &rank), error, errorSize);
    if (!isFailed && (rank < 1 || rank > 4)) {
        snprintf(error, errorSize, "unexpected output rank");
        isFailed = true;
    }
    if (!isFailed) isFailed = failed(api, api->GetDimensions(info, dimensions, rank), error, errorSize);
    api->ReleaseTensorTypeAndShapeInfo(info);
    *count = dimensions[0];
    return !isFailed;
}

int manga_ocr_run(MangaOCRSession *session, const float *pixels, int64_t height, int64_t width,
                  MangaOCRCharacter *characters, int capacity, char *error, size_t errorSize) {
    const OrtApi *api = session->api;
    const int64_t shape[4] = {1, 3, height, width};
    const char *inputNames[1] = {"img"};
    const char *outputNames[4] = {"boxes", "scores", "ids", "order"};
    OrtValue *input = NULL;
    OrtValue *outputs[4] = {NULL, NULL, NULL, NULL};
    int result = -1;

    // ONNX Runtime 은 입력을 고치지 않는다. C API 가 const 를 받지 않을 뿐이다.
    if (failed(api, api->CreateTensorWithDataAsOrtValue(
            session->memory, (void *)pixels, (size_t)(3 * height * width) * sizeof(float),
            shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &input), error, errorSize)) goto done;
    if (failed(api, api->Run(session->session, NULL, inputNames, (const OrtValue *const *)&input, 1,
                             outputNames, 4, outputs), error, errorSize)) goto done;

    int64_t boxCount = 0;
    int64_t orderCount = 0;
    if (!firstDimension(api, outputs[0], &boxCount, error, errorSize)) goto done;
    if (!firstDimension(api, outputs[3], &orderCount, error, errorSize)) goto done;

    int written = 0;
    if (boxCount > 0 && orderCount > 0) {
        float *boxes = NULL;
        float *scores = NULL;
        int64_t *ids = NULL;
        int64_t *order = NULL;
        if (failed(api, api->GetTensorMutableData(outputs[0], (void **)&boxes), error, errorSize)) goto done;
        if (failed(api, api->GetTensorMutableData(outputs[1], (void **)&scores), error, errorSize)) goto done;
        if (failed(api, api->GetTensorMutableData(outputs[2], (void **)&ids), error, errorSize)) goto done;
        if (failed(api, api->GetTensorMutableData(outputs[3], (void **)&order), error, errorSize)) goto done;
        for (int64_t i = 0; i < orderCount && written < capacity; i++) {
            const int64_t k = order[i];
            if (k < 0 || k >= boxCount) continue;
            characters[written++] = (MangaOCRCharacter){
                boxes[4 * k], boxes[4 * k + 1], boxes[4 * k + 2], boxes[4 * k + 3], scores[k], ids[k]
            };
        }
    }
    result = written;

done:
    for (int i = 0; i < 4; i++) {
        if (outputs[i] != NULL) api->ReleaseValue(outputs[i]);
    }
    if (input != NULL) api->ReleaseValue(input);
    return result;
}

void manga_ocr_destroy(MangaOCRSession *session) {
    if (session == NULL) return;
    if (session->memory != NULL) session->api->ReleaseMemoryInfo(session->memory);
    if (session->session != NULL) session->api->ReleaseSession(session->session);
    if (session->env != NULL) session->api->ReleaseEnv(session->env);
    free(session);
}
