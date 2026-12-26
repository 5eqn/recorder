#include "Encoder.h"
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/opt.h>

#define CHECK(expr) do { int err_ = (expr); if (err_ < 0) return err_; } while (0)

typedef struct {
    AVCodecContext *codec;
    AVStream *stream;
    AVFrame *frame;
    int64_t position;
    int64_t packets;
} Track;

struct Encoder {
    AVFormatContext *file;
    AVPacket *packet;
    Track video, audio;
    bool hardware;
};

static int add_track(Encoder *e, Track *track) {
    AVCodecContext *c = track->codec;
    AVStream *s = track->stream = avformat_new_stream(e->file, NULL);
    if (!s) return AVERROR(ENOMEM);
    s->time_base = c->time_base;
    if (c->codec_type == AVMEDIA_TYPE_VIDEO) s->avg_frame_rate = c->framerate;
    CHECK(avcodec_parameters_from_context(s->codecpar, c));
    AVFrame *f = track->frame = av_frame_alloc();
    if (!f) return AVERROR(ENOMEM);
    if (c->codec_type == AVMEDIA_TYPE_VIDEO) {
        f->width = c->width;
        f->height = c->height;
        f->format = c->pix_fmt;
        f->color_range = c->color_range;
        f->colorspace = c->colorspace;
    } else {
        f->format = c->sample_fmt;
        f->sample_rate = c->sample_rate;
        f->nb_samples = c->frame_size;
        CHECK(av_channel_layout_copy(&f->ch_layout, &c->ch_layout));
    }
    return av_frame_get_buffer(f, 0);
}

static int open_video(Encoder *e, int w, int h, int fps, int quality, bool hw) {
    const AVCodec *codec = avcodec_find_encoder_by_name(hw ? "h264_videotoolbox" : "libx264");
    if (!codec) return AVERROR_ENCODER_NOT_FOUND;
    AVCodecContext *c = e->video.codec = avcodec_alloc_context3(codec);
    if (!c) return AVERROR(ENOMEM);
    c->width = w;
    c->height = h;
    c->time_base = (AVRational){1, fps};
    c->framerate = (AVRational){fps, 1};
    c->pix_fmt = AV_PIX_FMT_NV12;
    c->color_range = AVCOL_RANGE_MPEG;
    c->colorspace = AVCOL_SPC_BT709;
    c->color_primaries = AVCOL_PRI_BT709;
    c->color_trc = AVCOL_TRC_BT709;
    c->gop_size = 2 * fps;
    c->max_b_frames = 2;
    c->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    CHECK(av_opt_set(c->priv_data, "profile", "high", 0));
    if (hw) {
        c->flags |= AV_CODEC_FLAG_QSCALE;
        c->global_quality = quality * FF_QP2LAMBDA;
        CHECK(av_opt_set_int(c->priv_data, "realtime", 1, 0));
        av_opt_set_int(c->priv_data, "spatial_aq", 1, 0);
        CHECK(av_opt_set(c->priv_data, "coder", "cabac", 0));
    } else {
        CHECK(av_opt_set(c->priv_data, "preset", "veryfast", 0));
        CHECK(av_opt_set_int(c->priv_data, "crf", quality < 50 ? 23 : quality > 50 ? 18 : 21, 0));
    }
    CHECK(avcodec_open2(c, codec, NULL));
    e->hardware = hw;
    return 0;
}

static int setup(Encoder *e, const char *path, int w, int h, int fps, int q, bool audio, bool software) {
    CHECK(avformat_alloc_output_context2(&e->file, NULL, "matroska", path));
    e->packet = av_packet_alloc();
    if (!e->packet) return AVERROR(ENOMEM);
    if (software || open_video(e, w, h, fps, q, true) < 0) {
        avcodec_free_context(&e->video.codec);
        CHECK(open_video(e, w, h, fps, q, false));
    }
    CHECK(add_track(e, &e->video));
    if (audio) {
        const AVCodec *aac = avcodec_find_encoder(AV_CODEC_ID_AAC);
        if (!aac) return AVERROR_ENCODER_NOT_FOUND;
        AVCodecContext *c = e->audio.codec = avcodec_alloc_context3(aac);
        if (!c) return AVERROR(ENOMEM);
        c->sample_fmt = AV_SAMPLE_FMT_FLTP;
        c->sample_rate = 48000;
        c->time_base = (AVRational){1, 48000};
        c->bit_rate = 160000;
        c->ch_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO;
        c->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        CHECK(avcodec_open2(c, aac, NULL));
        CHECK(add_track(e, &e->audio));
    }
    CHECK(avio_open(&e->file->pb, path, AVIO_FLAG_WRITE));
    CHECK(av_opt_set_int(e->file->priv_data, "cluster_time_limit", 1000, 0));
    return avformat_write_header(e->file, NULL);
}

Encoder *encoder_create(const char *path, int width, int height, int fps,
                        int quality, bool audio, bool software, int *error) {
    Encoder *e = calloc(1, sizeof(*e));
    *error = e ? setup(e, path, width, height, fps, quality, audio, software) : AVERROR(ENOMEM);
    if (*error < 0) {
        encoder_destroy(e);
        return NULL;
    }
    return e;
}

bool encoder_hardware(Encoder *e) { return e->hardware; }

static int submit(Encoder *e, Track *t, AVFrame *frame) {
    CHECK(avcodec_send_frame(t->codec, frame));
    AVPacket *p = e->packet;
    for (;;) {
        int status = avcodec_receive_packet(t->codec, p);
        if (status == AVERROR(EAGAIN) || status == AVERROR_EOF) return 0;
        CHECK(status);
        p->stream_index = t->stream->index;
        // VideoToolbox can return decode timestamps one tick too late for
        // reordered frames. We supply CFR input, so count in decode order.
        if (t == &e->video && e->hardware)
            p->dts = t->packets++ - t->codec->max_b_frames;
        if (!p->duration) p->duration = t == &e->video ? 1 : t->codec->frame_size;
        av_packet_rescale_ts(p, t->codec->time_base, t->stream->time_base);
        CHECK(av_interleaved_write_frame(e->file, p));
        CHECK(e->file->pb->error);
    }
}

int encoder_image(Encoder *e, CVPixelBufferRef image) {
    AVFrame *f = e->video.frame;
    if (CVPixelBufferGetPixelFormatType(image) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
        CVPixelBufferGetWidth(image) != (size_t)f->width || CVPixelBufferGetHeight(image) != (size_t)f->height)
        return AVERROR(EINVAL);
    // Replace busy buffers without copying the previous picture.
    if (!av_frame_is_writable(f)) {
        AVFrame *fresh = av_frame_alloc();
        if (!fresh) return AVERROR(ENOMEM);
        fresh->width = f->width;
        fresh->height = f->height;
        fresh->format = f->format;
        fresh->colorspace = f->colorspace;
        fresh->color_range = f->color_range;
        av_frame_free(&e->video.frame);
        f = e->video.frame = fresh;
        CHECK(av_frame_get_buffer(f, 0));
    }
    if (CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly)) return AVERROR(EIO);
    for (int i = 0; i < 2; ++i) {
        uint8_t *src = CVPixelBufferGetBaseAddressOfPlane(image, i);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(image, i);
        for (int row = 0; row < (f->height >> i); ++row)
            memcpy(f->data[i] + row * f->linesize[i], src + row * stride, f->width);
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    return 0;
}

// ScreenCaptureKit may stop sending pictures on a still desktop.
int encoder_advance(Encoder *e, int64_t frameCount) {
    Track *v = &e->video;
    if (frameCount - v->position > 10 * v->codec->framerate.num) return AVERROR(ETIMEDOUT);
    while (v->position < frameCount) {
        v->frame->pts = v->position++;
        CHECK(submit(e, v, v->frame));
    }
    return 0;
}

// Map timestamps to the video origin, padding silence and trimming overlap.
int encoder_audio(Encoder *e, const float *left, const float *right, int stride,
                  int count, int64_t start) {
    Track *a = &e->audio;
    AVFrame *f = a->frame;
    if (!f || start - a->position > 480000) return AVERROR(EINVAL);
    while (a->position < start + count) {
        int offset = a->position % f->nb_samples;
        if (!offset) {
            CHECK(av_frame_make_writable(f));
            f->pts = a->position;
        }
        int64_t index = a->position - start;
        int n = FFMIN(f->nb_samples - offset, index < 0 ? -index : count - index);
        for (int channel = 0; channel < 2; ++channel) {
            float *dst = (float *)f->data[channel] + offset;
            const float *src = channel ? right : left;
            if (index < 0 || !src) memset(dst, 0, n * sizeof(float));
            else for (int j = 0; j < n; ++j) dst[j] = src[(index + j) * stride];
        }
        a->position += n;
        if (offset + n == f->nb_samples) CHECK(submit(e, a, f));
    }
    return 0;
}

int encoder_finish(Encoder *e) {
    Track *a = &e->audio;
    if (a->codec) {
        int size = a->codec->frame_size;
        int64_t end = av_rescale_q(e->video.position, e->video.codec->time_base, a->codec->time_base);
        end = FFMAX(end, a->position);
        CHECK(encoder_audio(e, NULL, NULL, 0, 0, (end + size - 1) / size * size));
        CHECK(submit(e, a, NULL));
    }
    CHECK(submit(e, &e->video, NULL));
    CHECK(av_write_trailer(e->file));
    CHECK(e->file->pb->error);
    return avio_closep(&e->file->pb);
}

void encoder_destroy(Encoder *e) {
    if (!e) return;
    av_packet_free(&e->packet);
    av_frame_free(&e->video.frame);
    av_frame_free(&e->audio.frame);
    avcodec_free_context(&e->video.codec);
    avcodec_free_context(&e->audio.codec);
    if (e->file) {
        avio_closep(&e->file->pb);
        avformat_free_context(e->file);
    }
    free(e);
}

void encoder_message(int code, char *message, size_t size) {
    av_strerror(code, message, size);
}
