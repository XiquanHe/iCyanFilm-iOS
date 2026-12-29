#pragma once
#include <stdint.h>
#include <stddef.h>
#include "../../app/src/main/cpp/nikon_wifi.h"
#include "../../app/src/main/cpp/camera_wifi.h"
#ifdef __cplusplus
extern "C" {
#endif

void *cyanCreate(const uint16_t *pixels, int width, int height);
void cyanRelease(void *handle);
void cyanClassify(const uint8_t *rgba, uint8_t *planes);
void cyanSmoothingMask(const uint8_t *rgba, const uint8_t *planes, uint8_t *output);
int cyanDraw(void *handle, const float *input, size_t length, const uint8_t *lut,
             size_t lutLength, const uint8_t *planes, size_t planesLength,
             int depth, uint8_t *output, size_t outputLength);
#ifdef __cplusplus
}
#endif
