#ifndef AIROOM_WINDOWS_SPEECH_H
#define AIROOM_WINDOWS_SPEECH_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Each string passed to visitor is UTF-8, valid for the duration of that call.
typedef void (*ARVoiceVisitor)(void *, const char *, const char *, const char *);
void ar_list_voices(void *context, ARVoiceVisitor visitor);

// Synthesis is synchronous on a worker thread. The job owns the complete WAVE
// file until released. Cancellation can be requested from any thread.
typedef struct ARSpeechJob ARSpeechJob;
ARSpeechJob *ar_speech_job(void);
void ar_speech_cancel(ARSpeechJob *job);
void ar_speech_release(ARSpeechJob *job);
int32_t ar_synthesize(ARSpeechJob *job, const char *line, const char *voice, const char *language,
                      double rate, double pitch, const uint8_t **data, size_t *length);

// One PCM16 mono buffer on the default device. This does not set its volume.
typedef struct ARSpeechOutput ARSpeechOutput;
ARSpeechOutput *ar_speech_play(const int16_t *samples, uint32_t frames, uint32_t rate);
// Nonnegative values are sample offsets. Only WHDR_DONE means normal completion.
enum { AR_SPEECH_DONE = -1, AR_SPEECH_OUTPUT_ERROR = -2 };
int64_t ar_speech_position(ARSpeechOutput *output);
void ar_speech_stop(ARSpeechOutput *output);

#ifdef __cplusplus
}
#endif
#endif
