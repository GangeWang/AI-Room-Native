#include "RoomSpeech.h"
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <mmsystem.h>
#include <memory>
#include <vector>

// waveOut retains the header and samples until playback ends or Reset returns.
// The caller serializes play, position and stop on its main actor.
struct ARSpeechOutput {
    HWAVEOUT device{};
    WAVEHDR header{};
    uint32_t rate{};
    std::vector<int16_t> samples;

    ~ARSpeechOutput() {
        if (!device) return;
        waveOutReset(device);
        if (header.dwFlags & WHDR_PREPARED) waveOutUnprepareHeader(device, &header, sizeof(header));
        waveOutClose(device);
    }
};

ARSpeechOutput *ar_speech_play(const int16_t *samples, uint32_t frames, uint32_t rate) {
    if (!samples || !frames || frames > 16 * 1024 * 1024 || !rate || rate > 192000) return nullptr;
    try {
        auto out = std::make_unique<ARSpeechOutput>();
        out->samples.assign(samples, samples + frames);
        out->rate = rate;
        WAVEFORMATEX format{WAVE_FORMAT_PCM, 1, rate, rate * 2, 2, 16, 0};
        if (waveOutOpen(&out->device, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL) != MMSYSERR_NOERROR) return nullptr;
        auto &header = out->header;
        header.lpData = reinterpret_cast<LPSTR>(out->samples.data());
        header.dwBufferLength = frames * 2;
        if (waveOutPrepareHeader(out->device, &header, sizeof(header)) != MMSYSERR_NOERROR ||
            waveOutWrite(out->device, &header, sizeof(header)) != MMSYSERR_NOERROR) return nullptr;
        return out.release();
    } catch (...) {
        return nullptr;
    }
}

int64_t ar_speech_position(ARSpeechOutput *out) {
    if (out->header.dwFlags & WHDR_DONE) return AR_SPEECH_DONE;
    MMTIME position{};
    position.wType = TIME_SAMPLES;
    if (waveOutGetPosition(out->device, &position, sizeof(position)) != MMSYSERR_NOERROR) return AR_SPEECH_OUTPUT_ERROR;
    switch (position.wType) {
        case TIME_SAMPLES: return position.u.sample;
        case TIME_BYTES: return position.u.cb / 2;
        case TIME_MS: return static_cast<int64_t>(position.u.ms) * out->rate / 1000;
        default: return AR_SPEECH_OUTPUT_ERROR;
    }
}

void ar_speech_stop(ARSpeechOutput *output) { delete output; }
