// Android audio backend for Loomis (`loomis_audio_*`).
//
// The engine's audio module uploads 16-bit PCM sounds and plays them on independent
// channels. This backend owns an OpenSL ES buffer-queue player at 48 kHz stereo and mixes
// every active channel (with looping and per-channel gain) into each output buffer. OpenSL
// runs its callback on a separate thread, so all mixer state is protected by one mutex.
// If no audio device can be opened the engine still runs silently.

#include <SLES/OpenSLES.h>
#include <SLES/OpenSLES_Android.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define LOOMIS_AUDIO_MAX_SOUNDS 64
#define LOOMIS_AUDIO_MAX_CHANNELS 32
#define LOOMIS_AUDIO_SAMPLE_RATE 48000
#define LOOMIS_AUDIO_BUFFER_FRAMES 1024
#define LOOMIS_AUDIO_BUFFER_COUNT 4
#define LOOMIS_AUDIO_BUFFER_SAMPLES (LOOMIS_AUDIO_BUFFER_FRAMES * 2)

struct loomis_sound {
    int16_t *pcm;
    uint32_t frames;
    uint32_t sample_rate;
    uint32_t channels;
};

struct loomis_channel {
    int active;
    uint32_t sound_handle;
    float volume;
    int loop;
    double position;
};

static pthread_mutex_t audio_mutex = PTHREAD_MUTEX_INITIALIZER;
static struct loomis_sound sounds[LOOMIS_AUDIO_MAX_SOUNDS];
static struct loomis_channel channels[LOOMIS_AUDIO_MAX_CHANNELS];

static SLObjectItf engine_object = NULL;
static SLEngineItf engine_interface = NULL;
static SLObjectItf output_mix_object = NULL;
static SLObjectItf player_object = NULL;
static SLPlayItf play_interface = NULL;
static SLAndroidSimpleBufferQueueItf buffer_queue = NULL;
static int engine_attempted = 0;
static int16_t mix_buffers[LOOMIS_AUDIO_BUFFER_COUNT][LOOMIS_AUDIO_BUFFER_SAMPLES];
static float mix_accum[LOOMIS_AUDIO_BUFFER_SAMPLES];
static uint32_t next_buffer = 0;

static float clamp_volume(float value) {
    if (!isfinite(value)) return 0.5f;
    if (value < 0.0f) return 0.0f;
    if (value > 8.0f) return 8.0f;
    return value;
}

// Caller holds audio_mutex.
static void mix_into_locked(int16_t *output, uint32_t frames) {
    memset(mix_accum, 0, (size_t)frames * 2 * sizeof(float));
    for (uint32_t index = 0; index < LOOMIS_AUDIO_MAX_CHANNELS; index += 1) {
        struct loomis_channel *channel = &channels[index];
        if (!channel->active) continue;
        if (channel->sound_handle == 0 || channel->sound_handle >= LOOMIS_AUDIO_MAX_SOUNDS) {
            channel->active = 0;
            continue;
        }
        const struct loomis_sound *sound = &sounds[channel->sound_handle];
        if (sound->pcm == NULL || sound->frames == 0) {
            channel->active = 0;
            continue;
        }
        const uint32_t source_frames = sound->frames;
        const double source_step = (double)sound->sample_rate / (double)LOOMIS_AUDIO_SAMPLE_RATE;
        const float gain = channel->volume;
        double position = channel->position;
        for (uint32_t frame = 0; frame < frames; frame += 1) {
            if (position >= (double)source_frames) {
                if (channel->loop) {
                    position = fmod(position, (double)source_frames);
                } else {
                    channel->active = 0;
                    break;
                }
            }
            const uint32_t first = (uint32_t)position;
            uint32_t second = first + 1;
            if (second >= source_frames) second = channel->loop ? 0 : first;
            const float fraction = (float)(position - (double)first);
            float left;
            float right;
            if (sound->channels == 1) {
                const float a = (float)sound->pcm[first];
                const float b = (float)sound->pcm[second];
                left = a + (b - a) * fraction;
                right = left;
            } else {
                const float a_left = (float)sound->pcm[first * 2];
                const float a_right = (float)sound->pcm[first * 2 + 1];
                const float b_left = (float)sound->pcm[second * 2];
                const float b_right = (float)sound->pcm[second * 2 + 1];
                left = a_left + (b_left - a_left) * fraction;
                right = a_right + (b_right - a_right) * fraction;
            }
            mix_accum[frame * 2] += left * gain;
            mix_accum[frame * 2 + 1] += right * gain;
            position += source_step;
        }
        channel->position = position;
    }
    for (uint32_t sample = 0; sample < frames * 2; sample += 1) {
        float value = mix_accum[sample];
        if (value > 32767.0f) value = 32767.0f;
        if (value < -32768.0f) value = -32768.0f;
        output[sample] = (int16_t)value;
    }
}

static void buffer_queue_callback(SLAndroidSimpleBufferQueueItf queue, void *context) {
    (void)context;
    pthread_mutex_lock(&audio_mutex);
    int16_t *buffer = mix_buffers[next_buffer];
    next_buffer = (next_buffer + 1) % LOOMIS_AUDIO_BUFFER_COUNT;
    mix_into_locked(buffer, LOOMIS_AUDIO_BUFFER_FRAMES);
    (*queue)->Enqueue(queue, buffer, (SLuint32)(LOOMIS_AUDIO_BUFFER_FRAMES * 2 * sizeof(int16_t)));
    pthread_mutex_unlock(&audio_mutex);
}

// Caller holds audio_mutex. Initializes OpenSL lazily; failures leave audio silent.
static void ensure_engine_locked(void) {
    if (engine_attempted) return;
    engine_attempted = 1;

    SLresult result = slCreateEngine(&engine_object, 0, NULL, 0, NULL, NULL);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*engine_object)->Realize(engine_object, SL_BOOLEAN_FALSE);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*engine_object)->GetInterface(engine_object, SL_IID_ENGINE, &engine_interface);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*engine_interface)->CreateOutputMix(engine_interface, &output_mix_object, 0, NULL, NULL);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*output_mix_object)->Realize(output_mix_object, SL_BOOLEAN_FALSE);
    if (result != SL_RESULT_SUCCESS) return;

    SLDataLocator_AndroidSimpleBufferQueue locator = {
        SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE,
        LOOMIS_AUDIO_BUFFER_COUNT,
    };
    SLDataFormat_PCM format = {
        SL_DATAFORMAT_PCM,
        2,
        SL_SAMPLINGRATE_48,
        SL_PCMSAMPLEFORMAT_FIXED_16,
        SL_PCMSAMPLEFORMAT_FIXED_16,
        SL_SPEAKER_FRONT_LEFT | SL_SPEAKER_FRONT_RIGHT,
        SL_BYTEORDER_LITTLEENDIAN,
    };
    SLDataSource source = { &locator, &format };
    SLDataLocator_OutputMix output_locator = { SL_DATALOCATOR_OUTPUTMIX, output_mix_object };
    SLDataSink sink = { &output_locator, NULL };
    const SLInterfaceID interfaces[1] = { SL_IID_ANDROIDSIMPLEBUFFERQUEUE };
    const SLboolean required[1] = { SL_BOOLEAN_TRUE };
    result = (*engine_interface)->CreateAudioPlayer(
        engine_interface,
        &player_object,
        &source,
        &sink,
        1,
        interfaces,
        required);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*player_object)->Realize(player_object, SL_BOOLEAN_FALSE);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*player_object)->GetInterface(player_object, SL_IID_PLAY, &play_interface);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*player_object)->GetInterface(player_object, SL_IID_ANDROIDSIMPLEBUFFERQUEUE, &buffer_queue);
    if (result != SL_RESULT_SUCCESS) return;
    result = (*buffer_queue)->RegisterCallback(buffer_queue, buffer_queue_callback, NULL);
    if (result != SL_RESULT_SUCCESS) return;

    memset(mix_buffers[0], 0, sizeof(mix_buffers[0]));
    next_buffer = 1;
    result = (*buffer_queue)->Enqueue(buffer_queue, mix_buffers[0], (SLuint32)sizeof(mix_buffers[0]));
    if (result != SL_RESULT_SUCCESS) return;
    result = (*play_interface)->SetPlayState(play_interface, SL_PLAYSTATE_PLAYING);
    if (result != SL_RESULT_SUCCESS) return;
}

// Caller holds audio_mutex.
static uint32_t start_channel_locked(uint32_t handle, float volume, uint32_t loop) {
    if (handle == 0 || handle >= LOOMIS_AUDIO_MAX_SOUNDS) return 0;
    if (sounds[handle].pcm == NULL || sounds[handle].frames == 0) return 0;
    for (uint32_t index = 0; index < LOOMIS_AUDIO_MAX_CHANNELS; index += 1) {
        struct loomis_channel *channel = &channels[index];
        if (channel->active) continue;
        channel->active = 1;
        channel->sound_handle = handle;
        channel->volume = clamp_volume(volume);
        channel->loop = loop != 0;
        channel->position = 0.0;
        ensure_engine_locked();
        return index + 1;
    }
    return 0;
}

uint32_t loomis_audio_upload(uint32_t sample_rate, uint32_t channels_in, const int16_t *pcm, uint32_t frame_count) {
    if (sample_rate == 0 || sample_rate > 384000 || channels_in == 0 || channels_in > 2 || frame_count == 0 || pcm == NULL) {
        return 0;
    }
    const uint64_t sample_count = (uint64_t)frame_count * channels_in;
    if (sample_count > (uint64_t)SIZE_MAX / sizeof(int16_t)) return 0;
    int16_t *copy = (int16_t *)malloc((size_t)sample_count * sizeof(int16_t));
    if (copy == NULL) return 0;
    memcpy(copy, pcm, (size_t)sample_count * sizeof(int16_t));
    pthread_mutex_lock(&audio_mutex);
    uint32_t handle = 0;
    for (uint32_t index = 1; index < LOOMIS_AUDIO_MAX_SOUNDS; index += 1) {
        if (sounds[index].pcm != NULL) continue;
        sounds[index].pcm = copy;
        sounds[index].frames = frame_count;
        sounds[index].sample_rate = sample_rate;
        sounds[index].channels = channels_in;
        handle = index;
        break;
    }
    pthread_mutex_unlock(&audio_mutex);
    if (handle == 0) free(copy);
    return handle;
}

void loomis_audio_play(uint32_t handle, float volume, uint32_t loop) {
    pthread_mutex_lock(&audio_mutex);
    (void)start_channel_locked(handle, volume, loop);
    pthread_mutex_unlock(&audio_mutex);
}

uint32_t loomis_audio_play_channel(uint32_t handle, float volume, uint32_t loop) {
    pthread_mutex_lock(&audio_mutex);
    const uint32_t channel = start_channel_locked(handle, volume, loop);
    pthread_mutex_unlock(&audio_mutex);
    return channel;
}

void loomis_audio_stop(uint32_t channel) {
    if (channel == 0 || channel > LOOMIS_AUDIO_MAX_CHANNELS) return;
    pthread_mutex_lock(&audio_mutex);
    channels[channel - 1].active = 0;
    pthread_mutex_unlock(&audio_mutex);
}

void loomis_audio_set_volume(uint32_t channel, float volume) {
    if (channel == 0 || channel > LOOMIS_AUDIO_MAX_CHANNELS) return;
    pthread_mutex_lock(&audio_mutex);
    channels[channel - 1].volume = clamp_volume(volume);
    pthread_mutex_unlock(&audio_mutex);
}
