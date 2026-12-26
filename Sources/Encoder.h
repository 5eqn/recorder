#pragma once
#include <CoreVideo/CoreVideo.h>
#include <stdint.h>

typedef struct Encoder Encoder;

// All calls on a given encoder are serialized by the capture queue.
Encoder *encoder_create(const char *path, int width, int height, int fps,
                        int quality, bool audio, bool software, int *error);
bool encoder_hardware(Encoder *e);
int encoder_image(Encoder *e, CVPixelBufferRef image);
int encoder_advance(Encoder *e, int64_t frameCount);
int encoder_audio(Encoder *e, const float *left, const float *right, int stride,
                  int count, int64_t start);
int encoder_finish(Encoder *e);
void encoder_destroy(Encoder *e);
void encoder_message(int code, char *message, size_t size);
