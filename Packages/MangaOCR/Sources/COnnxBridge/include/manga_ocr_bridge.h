//
//  manga_ocr_bridge.h
//  MangaOCR
//
//  추가(2026-12): ONNX Runtime C API 를 Swift 에서 쓰기 쉽게 감싼 것.
//

#ifndef MANGA_OCR_BRIDGE_H
#define MANGA_OCR_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MangaOCRSession MangaOCRSession;

/// 글자 하나. 상자는 모델 입력 그림의 픽셀 좌표(왼쪽 위 원점).
typedef struct {
    float x0, y0, x1, y1;
    float score;
    int64_t classIndex;
} MangaOCRCharacter;

/// 실패하면 NULL 을 돌려주고 error 에 이유를 쓴다.
MangaOCRSession *manga_ocr_create(const char *modelPath, int threads, char *error, size_t errorSize);

/// pixels: [1, 3, height, width], 0~255. 읽는 순서대로 최대 capacity 개를 쓴다.
/// 글자 수를 돌려주고, 실패하면 -1 을 돌려준다. 여러 스레드에서 동시에 불러도 된다.
int manga_ocr_run(MangaOCRSession *session, const float *pixels, int64_t height, int64_t width,
                  MangaOCRCharacter *characters, int capacity, char *error, size_t errorSize);

void manga_ocr_destroy(MangaOCRSession *session);

#ifdef __cplusplus
}
#endif

#endif
