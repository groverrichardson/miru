// Evens out loud and quiet in files mpv plays, with the same rule as VolumeLeveler.swift: quickly down when it's too
// loud, slowly up when it's quiet, not at all through silence. And a ceiling for bangs that come out of nowhere.
//
// MPVKit's build of FFmpeg has no filter that levels, and there's no way to hand it one. What works: its filters are
// linked in one by one, so a filter defined here under the name of one nobody uses ("superequalizer") takes its place
// in the list. Everything else in the library stays as it is.
//
// FFmpeg keeps two structs to itself, so they're written out here as they are in 11.14 (FFmpeg 8.1, MPVKit 1.0.0, a
// pinned version). Read from the library itself. miru_leveler_ready() says no to any other version, and
// then nothing is leveled. When MPVKit is updated: check both structs, then the version numbers below.

#include <Libavfilter/avfilter.h>
#include <Libavutil/mem.h>
#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#define FITS_MAJOR 11
#define FITS_MINOR 14

struct AVFilterPad {
    const char *name;
    enum AVMediaType type;
    int flags;
    void *get_buffer;
    int (*filter_frame)(AVFilterLink *link, AVFrame *frame);
    int (*request_frame)(AVFilterLink *link);
    int (*config_props)(AVFilterLink *link);
};

typedef struct FFFilter {
    AVFilter p;
    uint8_t nb_inputs, nb_outputs, formats_state;
    int (*preinit)(AVFilterContext *);
    int (*init)(AVFilterContext *);
    void (*uninit)(AVFilterContext *);
    union { void *function; enum AVSampleFormat sample_fmt; } formats;
    int priv_size;
    int flags_internal;
    int (*process_command)(AVFilterContext *, const char *, const char *, char *, int, int);
    int (*activate)(AVFilterContext *);
} FFFilter;

_Static_assert(sizeof(struct AVFilterPad) == 48 && offsetof(struct AVFilterPad, filter_frame) == 24, "AVFilterPad changed");
_Static_assert(sizeof(FFFilter) == 112 && offsetof(FFFilter, formats) == 80 && offsetof(FFFilter, activate) == 104, "FFFilter changed");

enum { ONE_SAMPLE_FORMAT = 6 };

int ff_filter_frame(AVFilterLink *link, AVFrame *frame);

typedef struct {
    /// Where the slow leveling is.
    float gain;
    /// Where the ceiling is letting go after it held something down.
    float room;
    float *scratch;
    unsigned scratch_size;
    int pieces;
} Leveler;

// The same numbers as LevelerState.
static const float target = 0.1f, quietest = 0.003f, lowest = 0.35f, highest = 4.0f;
static const float down = 0.25f, up = 0.03f;
/// The sound is taken in steps of about this long, however the file cuts it up.
static const float step_seconds = 2048.0f / 48000.0f;

// The ceiling. Leveling only knows a bang is there once it has begun, so this holds for every single sample:
//   a spot the file itself has louder than `boosted_top` is never turned up,
//   anything quieter is never turned up past `boosted_top`,
//   and nothing goes over `top`, also not when surround is mixed down to two speakers.
static const float boosted_top = 0.63f, top = 0.98f;
/// It turns down this long before the bang, as far as the bang isn't at the very start of what was handed over.
static const float ahead_seconds = 0.005f;
/// And lets go again over about this long.
static const float release_seconds = 0.4f;

static int start(AVFilterContext *context) {
    Leveler *leveler = context->priv;
    leveler->gain = 1;
    leveler->room = highest;
    return 0;
}

static void stop(AVFilterContext *context) {
    Leveler *leveler = context->priv;
    av_freep(&leveler->scratch);
    leveler->scratch_size = 0;
}

/// How much of a channel reaches the left (0) and right (1) of two speakers, as mpv mixes it. The low rumble doesn't.
static float share(const AVChannelLayout *layout, int index, int side) {
    if (layout->nb_channels == 1) return 1;
    if (layout->nb_channels == 2) return index == side;
    switch (av_channel_layout_channel_from_index(layout, (unsigned)index)) {
        case AV_CHAN_FRONT_LEFT: return side == 0;
        case AV_CHAN_FRONT_RIGHT: return side == 1;
        case AV_CHAN_LOW_FREQUENCY: case AV_CHAN_LOW_FREQUENCY_2: return 0;
        case AV_CHAN_BACK_LEFT: case AV_CHAN_SIDE_LEFT: case AV_CHAN_FRONT_LEFT_OF_CENTER: case AV_CHAN_WIDE_LEFT: return side == 0 ? 0.7072f : 0;
        case AV_CHAN_BACK_RIGHT: case AV_CHAN_SIDE_RIGHT: case AV_CHAN_FRONT_RIGHT_OF_CENTER: case AV_CHAN_WIDE_RIGHT: return side == 1 ? 0.7072f : 0;
        default: return 0.7072f;
    }
}

/// The most a sample this high may be turned up.
static float allowed(float height) {
    if (!(height > 0)) return highest;
    // Never all the way to nothing, whatever a broken file holds, or it couldn't find its way back up.
    if (height > top) return fmaxf(top / height, 0.01f);
    if (height >= boosted_top) return 1;
    return fminf(boosted_top / height, highest);
}

/// Keeps `turn`, the gain wanted for each sample, under the ceiling. `height` is how high each sample goes at most, and
/// is written over. Backwards first, so it's already down when a bang comes. Then forwards, letting go slowly.
static void hold_down(float *room, float *turn, float *height, int count, float rate) {
    const float climb = highest / (ahead_seconds * rate), release = 1 + 1 / (release_seconds * rate);
    float next = highest;
    for (int i = count - 1; i >= 0; i--) {
        next = fminf(allowed(height[i]), next + climb);
        height[i] = next;
    }
    for (int i = 0; i < count; i++) {
        *room = fminf(height[i], *room * release);
        turn[i] = fminf(turn[i], *room);
    }
}

/// For Apple's player (VolumeLeveler.swift), which does its own leveling: glides from one gain to the next across the
/// samples, under the same ceiling. `room` starts at 4 and is kept between calls. `scratch` holds twice `count`.
/// Apple doesn't say which channel is which, so surround counts as if all of it met in one speaker.
void miru_glide_under_ceiling(float *room, float *const *channels, int channel_count, int stride, int count,
                              float *scratch, float from, float to, float rate) {
    float *height = scratch, *turn = scratch + count;
    if (count <= 0 || channel_count <= 0) return;
    memset(height, 0, sizeof(float) * (size_t)count);
    memset(turn, 0, sizeof(float) * (size_t)count);
    for (int c = 0; c < channel_count; c++) {
        for (int i = 0; i < count; i++) {
            const float size = fabsf(channels[c][i * stride]);
            height[i] = fmaxf(height[i], size);
            turn[i] += size;
        }
    }
    if (channel_count > 2) for (int i = 0; i < count; i++) height[i] = fmaxf(height[i], 0.7072f * turn[i]);
    const float glide = (to - from) / (float)count;
    for (int i = 0; i < count; i++) turn[i] = from + glide * (float)i;
    hold_down(room, turn, height, count, rate > 0 ? rate : 48000);
    for (int c = 0; c < channel_count; c++) for (int i = 0; i < count; i++) channels[c][i * stride] *= turn[i];
}

/// Returns 0 when there's no memory for it. Then the sound goes through as it is.
static int level(Leveler *leveler, AVFrame *frame) {
    const int channels = frame->ch_layout.nb_channels, count = frame->nb_samples;
    const float rate = frame->sample_rate > 0 ? (float)frame->sample_rate : 48000;
    if (count <= 0 || channels <= 0) return 1;
    // Left, right, the highest of anything, and what to turn it by.
    av_fast_malloc(&leveler->scratch, &leveler->scratch_size, sizeof(float) * (size_t)count * 4);
    if (!leveler->scratch) return 0;
    float *sides[2] = { leveler->scratch, leveler->scratch + count }, *height = leveler->scratch + 2 * count, *turn = leveler->scratch + 3 * count;
    memset(leveler->scratch, 0, sizeof(float) * (size_t)count * 3);
    for (int c = 0; c < channels; c++) {
        const float *samples = (const float *)frame->extended_data[c];
        const float left = share(&frame->ch_layout, c, 0), right = share(&frame->ch_layout, c, 1);
        for (int i = 0; i < count; i++) {
            sides[0][i] += left * samples[i];
            sides[1][i] += right * samples[i];
            height[i] = fmaxf(height[i], fabsf(samples[i]));
        }
    }
    for (int i = 0; i < count; i++) height[i] = fmaxf(height[i], fmaxf(fabsf(sides[0][i]), fabsf(sides[1][i])));

    // The slow leveling, step by step, by the louder of the two sides. It glides, so there are no clicks.
    const int most = (int)(rate * step_seconds) > 0 ? (int)(rate * step_seconds) : 1;
    for (int from = 0; from < count; from += most) {
        const int long_ = count - from < most ? count - from : most;
        float power = 0;
        for (int s = 0; s < 2; s++) {
            float sum = 0;
            for (int i = from; i < from + long_; i++) sum += sides[s][i] * sides[s][i];
            power = fmaxf(power, sum / (float)long_);
        }
        const float loudness = sqrtf(power);
        float next = leveler->gain;
        if (isfinite(loudness) && loudness > quietest) {
            const float wanted = fminf(fmaxf(target / loudness, lowest), highest);
            next += (wanted - next) * (1 - powf(1 - (wanted < next ? down : up), (float)long_ / rate / step_seconds));
        }
        const float glide = (next - leveler->gain) / (float)long_;
        for (int i = 0; i < long_; i++) turn[from + i] = leveler->gain + glide * (float)i;
        leveler->gain = next;
    }

    hold_down(&leveler->room, turn, height, count, rate);
    for (int c = 0; c < channels; c++) {
        float *samples = (float *)frame->extended_data[c];
        for (int i = 0; i < count; i++) samples[i] *= turn[i];
    }
    return 1;
}

static int frame_in(AVFilterLink *link, AVFrame *frame) {
    AVFilterContext *context = link->dst;
#ifdef DEBUG
    // For trying what the player does when this fails partway: after so many pieces of sound.
    const char *breaks = getenv("MIRU_DEV_BREAK_SOUND");
    if (breaks && ++((Leveler *)context->priv)->pieces > atoi(breaks)) { av_frame_free(&frame); return AVERROR(EINVAL); }
#endif
    // Without memory for a copy the sound goes on as it is. Never no sound.
    if (av_frame_make_writable(frame) >= 0) level(context->priv, frame);
    return ff_filter_frame(context->outputs[0], frame);
}

static const AVFilterPad inputs[] = {{ .name = "default", .type = AVMEDIA_TYPE_AUDIO, .filter_frame = frame_in }};
static const AVFilterPad outputs[] = {{ .name = "default", .type = AVMEDIA_TYPE_AUDIO }};

const FFFilter ff_af_superequalizer = {
    .p = { .name = "mirulevel", .description = "Evens out loud and quiet.", .inputs = inputs, .outputs = outputs },
    .nb_inputs = 1, .nb_outputs = 1, .formats_state = ONE_SAMPLE_FORMAT,
    .init = start,
    .uninit = stop,
    .formats = { .sample_fmt = AV_SAMPLE_FMT_FLTP },
    .priv_size = sizeof(Leveler),
};

int miru_leveler_ready(void) {
    unsigned version = avfilter_version();
    return AV_VERSION_MAJOR(version) == FITS_MAJOR && AV_VERSION_MINOR(version) == FITS_MINOR
        && avfilter_get_by_name("mirulevel") == &ff_af_superequalizer.p;
}
