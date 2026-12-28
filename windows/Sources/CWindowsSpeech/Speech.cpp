#include "RoomSpeech.h"
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <roapi.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Media.SpeechSynthesis.h>
#include <atomic>
#include <chrono>
#include <new>
#include <vector>

namespace {
using namespace winrt::Windows::Media::SpeechSynthesis;
using namespace winrt::Windows::Storage::Streams;
using winrt::Windows::Foundation::AsyncStatus;
using namespace std::chrono_literals;

struct Apartment {
    HRESULT result = RoInitialize(RO_INIT_MULTITHREADED);
    ~Apartment() { if (SUCCEEDED(result)) RoUninitialize(); }
};
}

struct ARSpeechJob {
    std::atomic<bool> cancelled{false};
    std::vector<uint8_t> wave;

    template<class Operation>
    auto wait(const Operation &operation) {
        const auto deadline = std::chrono::steady_clock::now() + 45s;
        while (operation.Status() == AsyncStatus::Started) {
            if (cancelled || std::chrono::steady_clock::now() >= deadline) {
                operation.Cancel();
                throw winrt::hresult_canceled();
            }
            Sleep(10);
        }
        return operation.GetResults();
    }
};

ARSpeechJob *ar_speech_job() { return new (std::nothrow) ARSpeechJob; }
void ar_speech_cancel(ARSpeechJob *job) { job->cancelled = true; }
void ar_speech_release(ARSpeechJob *job) { delete job; }

void ar_list_voices(void *context, ARVoiceVisitor visitor) {
    try {
        Apartment apartment;
        if (FAILED(apartment.result) && apartment.result != RPC_E_CHANGED_MODE) return;
        for (auto voice : SpeechSynthesizer::AllVoices()) {
            auto id = winrt::to_string(voice.Id());
            auto name = winrt::to_string(voice.DisplayName());
            auto language = winrt::to_string(voice.Language());
            visitor(context, id.c_str(), name.c_str(), language.c_str());
        }
    } catch (...) {
        // A system with no speech components still supports a text-only show.
    }
}

int32_t ar_synthesize(ARSpeechJob *job, const char *line, const char *voice, const char *language,
                      double rate, double pitch, const uint8_t **data, size_t *length) {
    *data = nullptr;
    *length = 0;
    try {
        Apartment apartment;
        winrt::check_hresult(apartment.result);
        if (job->cancelled) throw winrt::hresult_canceled();
        SpeechSynthesizer synth;
        const auto id = winrt::to_hstring(voice), preferred = winrt::to_hstring(language);
        VoiceInformation fallback{nullptr};
        for (auto item : SpeechSynthesizer::AllVoices()) {
            if (!id.empty() && item.Id() == id) { fallback = item; break; }
            if (!fallback && item.Language() == preferred) fallback = item;
        }
        if (fallback) synth.Voice(fallback);
        auto options = synth.Options();
        options.SpeakingRate(rate);
        options.AudioPitch(pitch);
        auto stream = job->wait(synth.SynthesizeTextToStreamAsync(winrt::to_hstring(line)));
        const uint64_t size = stream.Size();
        if (!size || size > 32 * 1024 * 1024) return E_INVALIDARG;
        DataReader reader(stream.GetInputStreamAt(0));
        if (job->wait(reader.LoadAsync(static_cast<uint32_t>(size))) != size) return E_FAIL;
        job->wave.resize(static_cast<size_t>(size));
        reader.ReadBytes(job->wave);
        reader.Close();
        stream.Close();
        synth.Close();
        *data = job->wave.data();
        *length = job->wave.size();
        return S_OK;
    } catch (...) {
        return winrt::to_hresult();
    }
}
