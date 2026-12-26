#ifndef AIROOM_STUDIO_BITMAP_H
#define AIROOM_STUDIO_BITMAP_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
// Draw only the backdrop. OBS places real-time text and NDI video on top.
uint8_t *ar_live_background(uint32_t width, uint32_t height, size_t *size);
void ar_free_background(uint8_t *bytes);
#ifdef __cplusplus
}
#endif
#endif
