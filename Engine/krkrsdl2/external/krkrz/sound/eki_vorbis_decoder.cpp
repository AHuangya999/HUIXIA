/* Kirikiri 的 BGM 多半是 Ogg Vorbis，原来靠 Windows 插件 wuvorbis。
 * 这里用一份改过符号名的 stb_vorbis 直接解成 16bit PCM。
 */
#include "tjsCommHead.h"
#include "DebugIntf.h"
#include "StorageIntf.h"
#include "WaveIntf.h"

#include <cstdint>
#include <memory>
#include <vector>

extern "C" {
typedef struct eki_vorbis eki_vorbis;
typedef struct {
	unsigned int sample_rate;
	int channels;
	unsigned int setup_memory_required;
	unsigned int setup_temp_memory_required;
	unsigned int temp_memory_required;
	int max_frame_size;
} eki_vorbis_info;

eki_vorbis *eki_vorbis_open_memory(const unsigned char *data, int len, int *error, const void *alloc_buffer);
eki_vorbis_info eki_vorbis_get_info(eki_vorbis *f);
void eki_vorbis_close(eki_vorbis *f);
int eki_vorbis_seek(eki_vorbis *f, unsigned int sample_number);
unsigned int eki_vorbis_stream_length_in_samples(eki_vorbis *f);
int eki_vorbis_get_samples_float_interleaved(eki_vorbis *f, int channels, float *buffer, int num_floats);
}

namespace {

class tTVPWD_Vorbis : public tTVPWaveDecoder
{
	std::vector<unsigned char> Data;
	eki_vorbis *Vorbis;
	tTVPWaveFormat Format;
	std::vector<float> Scratch;

public:
	tTVPWD_Vorbis() : Vorbis(nullptr) {}
	~tTVPWD_Vorbis() override
	{
		if (Vorbis) eki_vorbis_close(Vorbis);
	}

	bool Open(std::unique_ptr<tTJSBinaryStream> stream)
	{
		if (!stream) return false;
		tjs_uint64 size = stream->GetSize();
		if (size < 4 || size > 96ull * 1024ull * 1024ull) return false;
		Data.resize(static_cast<size_t>(size));
		stream->SetPosition(0);
		stream->ReadBuffer(Data.data(), static_cast<tjs_uint>(size));

		int err = 0;
		Vorbis = eki_vorbis_open_memory(Data.data(), static_cast<int>(size), &err, nullptr);
		if (!Vorbis) return false;

		eki_vorbis_info info = eki_vorbis_get_info(Vorbis);
		if (info.channels < 1 || info.channels > 8 || info.sample_rate == 0) {
			eki_vorbis_close(Vorbis);
			Vorbis = nullptr;
			return false;
		}

		memset(&Format, 0, sizeof(Format));
		Format.SamplesPerSec = info.sample_rate;
		Format.Channels = static_cast<tjs_uint>(info.channels);
		Format.BitsPerSample = 16;
		Format.BytesPerSample = 2;
		Format.SpeakerConfig = 0;
		Format.IsFloat = false;
		Format.Seekable = true;
		unsigned int total = eki_vorbis_stream_length_in_samples(Vorbis);
		Format.TotalSamples = total;
		Format.TotalTime = info.sample_rate ? (tjs_uint64)total * 1000ull / info.sample_rate : 0;
		TVPAddLog(TJS_W("eki: ogg vorbis"));
		return true;
	}

	void GetFormat(tTVPWaveFormat &format) override { format = Format; }

	bool Render(void *buf, tjs_uint bufsamplelen, tjs_uint &rendered) override
	{
		rendered = 0;
		if (!Vorbis || bufsamplelen == 0) return false;
		const int channels = static_cast<int>(Format.Channels);
		Scratch.resize(static_cast<size_t>(bufsamplelen) * static_cast<size_t>(channels));
		int got = eki_vorbis_get_samples_float_interleaved(
			Vorbis, channels, Scratch.data(), static_cast<int>(Scratch.size()));
		if (got < 0) got = 0;
		if (static_cast<tjs_uint>(got) > bufsamplelen) got = static_cast<int>(bufsamplelen);
		tjs_int16 *out = static_cast<tjs_int16 *>(buf);
		const int count = got * channels;
		for (int i = 0; i < count; i++) {
			float sample = Scratch[static_cast<size_t>(i)];
			if (sample > 1.0f) sample = 1.0f;
			if (sample < -1.0f) sample = -1.0f;
			out[i] = static_cast<tjs_int16>(sample * 32767.0f);
		}
		rendered = static_cast<tjs_uint>(got);
		return rendered == bufsamplelen;
	}

	bool SetPosition(tjs_uint64 samplepos) override
	{
		if (!Vorbis) return false;
		if (samplepos > 0xffffffffull) return false;
		return eki_vorbis_seek(Vorbis, static_cast<unsigned int>(samplepos)) != 0;
	}
};

class tTVPWDC_Vorbis : public tTVPWaveDecoderCreator
{
public:
	tTVPWaveDecoder *Create(const ttstr &storagename, const ttstr &extension) override
	{
		if (extension != TJS_W(".ogg") && extension != TJS_W(".oga")) return nullptr;
		try {
			std::unique_ptr<tTJSBinaryStream> stream(TVPCreateStream(storagename, TJS_BS_READ));
			std::unique_ptr<tTVPWD_Vorbis> decoder(new tTVPWD_Vorbis());
			if (!decoder->Open(std::move(stream))) return nullptr;
			return decoder.release();
		} catch (...) {
			return nullptr;
		}
	}
};

tTVPWDC_Vorbis VorbisDecoderCreator;

} // namespace

void TVPRegisterVorbisDecoderCreator()
{
	TVPRegisterWaveDecoderCreator(&VorbisDecoderCreator);
}
