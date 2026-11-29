// SPDX-License-Identifier: GPL-2.0
/*
 * Amazon Echo Plus (2nd generation, "lidar") ALSA SoC machine driver
 *
 * Copyright (c) 2016 MediaTek Inc.
 *
 * Derived from the MediaTek/Amazon mt8167 driver in Amazon's GPL release.
 */

#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <sound/pcm_params.h>
#include <sound/soc.h>

#include "../../codecs/tlv320aic32x4.h"

/*
 * The DAC's MFP5 pin mutes the speaker amplifier when high. Without it the
 * DAC's power-up and power-down transients reach the speaker as pops. The
 * DAC comes up with MFP5 high (aic32x4-gpio-func).
 *
 * The amplifier has no status output, so its start-up time is a fixed
 * delay. Measured with a microphone over the speaker: enabled unmuted, it
 * pops loudly about 0.4 s after the enable; enabled muted it stays silent,
 * and the unmute is heard about 0.4 s after the MFP5 edge. So it is enabled
 * muted and unmuted after the delay. Each direction still makes one faint
 * click that neither the order nor a longer delay (up to 2 s) removes: the
 * unmute, and on power-down whichever of disabling and muting comes first
 * (the other one is then silent). Muting the DAC's line drivers first does
 * not help, that clicks by itself. It is disabled first and muted
 * afterwards, ready for the next start.
 */
#define LIDAR_AMP_SETTLE_MS	500
/* Every microphone ADC fills two 32 bit slots of the TDM frame. */
#define LIDAR_MIC_SLOT_WIDTH	32
#define LIDAR_MIC_MAX_CODECS	4

enum {
	LIDAR_OUTPUT_SPEAKER,
	LIDAR_OUTPUT_LINE,
};

/* What the speaker plays of a stereo stream ("Speaker Channel") */
enum {
	LIDAR_CHANNEL_MIX,
	LIDAR_CHANNEL_LEFT,
	LIDAR_CHANNEL_RIGHT,
};

static const unsigned int lidar_channel_path[] = {
	[LIDAR_CHANNEL_MIX] = AIC32X4_DAC_PATH_MIX,
	[LIDAR_CHANNEL_LEFT] = AIC32X4_DAC_PATH_LEFT,
	[LIDAR_CHANNEL_RIGHT] = AIC32X4_DAC_PATH_RIGHT,
};

enum {
	/* FE */
	DAI_LINK_DL1_PLAYBACK,
	DAI_LINK_MIC_CAPTURE,
	DAI_LINK_AWB_CAPTURE,
	DAI_LINK_LINEIN_CAPTURE,
	/* BE */
	DAI_LINK_I2S,
	DAI_LINK_MIC,
	DAI_LINK_DL_LOOPBACK,
};

struct lidar_priv {
	struct gpio_desc *amp_gpio;
	struct gpio_desc *mux_gpio;
	struct mutex lock;	/* route and channel */
	unsigned int route;
	unsigned int channel;
};

static struct snd_soc_component *lidar_dac(struct snd_soc_card *card)
{
	struct snd_soc_dai *dai = snd_soc_card_get_codec_dai(card, "tlv320aic32x4-hifi");

	return dai ? dai->component : NULL;
}

static void lidar_amp_mute(struct snd_soc_card *card, bool mute)
{
	struct snd_soc_component *dac = lidar_dac(card);

	if (!dac) {
		dev_err(card->dev, "DAC not found, speaker amplifier stays muted\n");
		return;
	}
	snd_soc_component_update_bits(dac, AIC32X4_GPIOCTL,
				      AIC32X4_MFP5_GPIO_OUT_HIGH,
				      mute ? AIC32X4_MFP5_GPIO_OUT_HIGH : 0);
}

static int lidar_amp_event(struct snd_soc_dapm_widget *w,
			   struct snd_kcontrol *kcontrol, int event)
{
	struct snd_soc_card *card = snd_soc_dapm_to_card(w->dapm);
	struct lidar_priv *priv = snd_soc_card_get_drvdata(card);

	if (SND_SOC_DAPM_EVENT_ON(event)) {
		gpiod_set_value_cansleep(priv->amp_gpio, 1);
		msleep(LIDAR_AMP_SETTLE_MS);
		lidar_amp_mute(card, false);
	} else {
		gpiod_set_value_cansleep(priv->amp_gpio, 0);
		lidar_amp_mute(card, true);
	}

	return 0;
}

/*
 * The output route picks the speaker or the 3.5 mm jack. GPIO109 low
 * connects the jack (Fire OS: "aux"), high leaves it disconnected. The
 * endpoint that is not selected is disabled, and the speaker endpoint (and
 * so the amplifier) is powered down before the switch moves away from it.
 *
 * The speaker is a two-way system: the left DAC channel drives the woofer
 * and the right one the tweeter, through a crossover in the DAC's biquads.
 * Both channels then play the mono mix of the stream, or one channel of it
 * ("Speaker Channel"). These are the coefficients Amazon's firmware loads
 * for its speaker path: a low-pass with inverted polarity for the woofer
 * (-3.5 dB at 1 kHz) and a fourth order high-pass for the tweeter (-3.4 dB
 * at 3 kHz). Without them the tweeter would get the full band, bass
 * included. The jack gets plain stereo: pass-through biquads, both channels.
 *
 * The codec swaps its filters at once, also while a stream keeps the DACs
 * running, and keeps the DACs muted until it has seen the swap
 * (tlv320aic32x4.c), so the tweeter never gets the unfiltered signal. The
 * DAC data path (mix, one channel, stereo) sits in front of the biquads:
 * changing it never takes the tweeter's high-pass away.
 */
static const u8 lidar_speaker_biquads[AIC32X4_BIQUAD_BYTES] = {
	/* left: woofer low-pass, polarity inverted, pass-through */
	0x00, 0x74, 0x50, 0x00, 0x74, 0x50, 0x00, 0x74, 0x50, 0x74, 0xc4, 0xcc, 0x94, 0xa5, 0x24,
	0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x7f, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	/* right: tweeter high-pass, twice, pass-through */
	0x65, 0x86, 0x3b, 0x9a, 0x79, 0xc5, 0x65, 0x86, 0x3b, 0x62, 0xc1, 0xc9, 0xaf, 0x6a, 0xa2,
	0x65, 0x86, 0x3b, 0x9a, 0x79, 0xc5, 0x65, 0x86, 0x3b, 0x62, 0xc1, 0xc9, 0xaf, 0x6a, 0xa2,
	0x7f, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
};

/* Three pass-through biquads (N0 = 1.0) per channel */
static void lidar_flat_biquads(u8 *c)
{
	memset(c, 0, AIC32X4_BIQUAD_BYTES);
	for (int i = 0; i < AIC32X4_BIQUAD_BYTES; i += 15) {
		c[i] = 0x7f;
		c[i + 1] = 0xff;
		c[i + 2] = 0xff;
	}
}

/*
 * Set a codec control through its kcontrol, so the codec driver keeps owning
 * it: the bytes, or the same value on every channel.
 */
static int lidar_codec_ctl(struct snd_soc_card *card, const char *name,
			   const u8 *bytes, long value)
{
	struct snd_kcontrol *kctl = snd_soc_card_get_kcontrol(card, name);
	struct snd_ctl_elem_info info = { };
	struct snd_ctl_elem_value *v;
	unsigned int i;
	int ret;

	if (!kctl)
		return -ENOENT;
	ret = kctl->info(kctl, &info);
	if (ret)
		return ret;
	v = kzalloc_obj(*v, GFP_KERNEL);
	if (!v)
		return -ENOMEM;
	if (bytes)
		memcpy(v->value.bytes.data, bytes, AIC32X4_BIQUAD_BYTES);
	else if (info.type == SNDRV_CTL_ELEM_TYPE_ENUMERATED)
		for (i = 0; i < info.count; i++)
			v->value.enumerated.item[i] = value;
	else
		for (i = 0; i < info.count; i++)
			v->value.integer.value[i] = value;
	ret = kctl->put(kctl, v);
	kfree(v);
	if (ret > 0)
		snd_ctl_notify(card->snd_card, SNDRV_CTL_EVENT_MASK_VALUE, &kctl->id);

	return ret < 0 ? ret : 0;
}

static int lidar_apply_route(struct snd_soc_card *card, unsigned int route)
{
	struct snd_soc_dapm_context *dapm = snd_soc_card_to_dapm(card);
	struct lidar_priv *priv = snd_soc_card_get_drvdata(card);
	u8 flat[AIC32X4_BIQUAD_BYTES];
	bool speaker = route == LIDAR_OUTPUT_SPEAKER;
	int ret;

	snd_soc_dapm_disable_pin(dapm, speaker ? "Line Out" : "Speaker");
	/* The jack is either the output or the line input */
	if (!speaker)
		snd_soc_dapm_disable_pin(dapm, "Line In");
	snd_soc_dapm_sync(dapm);

	/* Both take effect at once, see above */
	lidar_flat_biquads(flat);
	ret = lidar_codec_ctl(card, "DAC Biquad Coefficients",
			      speaker ? lidar_speaker_biquads : flat, 0);
	if (!ret)
		ret = lidar_codec_ctl(card, "DAC Data Path", NULL,
				      speaker ? lidar_channel_path[priv->channel] :
				      AIC32X4_DAC_PATH_STEREO);
	if (ret) {
		/* Never drive the tweeter without its high-pass */
		dev_err(card->dev, "cannot set the DAC filters: %d\n", ret);
		if (speaker)
			return ret;
	}

	gpiod_set_value_cansleep(priv->mux_gpio, speaker);
	snd_soc_dapm_enable_pin(dapm, speaker ? "Speaker" : "Line Out");
	if (speaker)
		snd_soc_dapm_enable_pin(dapm, "Line In");
	priv->route = route;

	return snd_soc_dapm_sync(dapm);
}

static int lidar_output_route_get(struct snd_kcontrol *kcontrol,
				  struct snd_ctl_elem_value *ucontrol)
{
	struct snd_soc_card *card = snd_kcontrol_chip(kcontrol);
	struct lidar_priv *priv = snd_soc_card_get_drvdata(card);

	ucontrol->value.enumerated.item[0] = priv->route;

	return 0;
}

static int lidar_output_route_put(struct snd_kcontrol *kcontrol,
				  struct snd_ctl_elem_value *ucontrol)
{
	struct snd_soc_card *card = snd_kcontrol_chip(kcontrol);
	struct lidar_priv *priv = snd_soc_card_get_drvdata(card);
	unsigned int route = ucontrol->value.enumerated.item[0];
	int ret;

	if (route > LIDAR_OUTPUT_LINE)
		return -EINVAL;

	guard(mutex)(&priv->lock);
	if (route == priv->route)
		return 0;
	ret = lidar_apply_route(card, route);

	return ret ? ret : 1;
}

static int lidar_speaker_channel_get(struct snd_kcontrol *kcontrol,
				     struct snd_ctl_elem_value *ucontrol)
{
	struct snd_soc_card *card = snd_kcontrol_chip(kcontrol);
	struct lidar_priv *priv = snd_soc_card_get_drvdata(card);

	ucontrol->value.enumerated.item[0] = priv->channel;

	return 0;
}

/* At once on the speaker; on the jack it waits for the speaker route */
static int lidar_speaker_channel_put(struct snd_kcontrol *kcontrol,
				     struct snd_ctl_elem_value *ucontrol)
{
	struct snd_soc_card *card = snd_kcontrol_chip(kcontrol);
	struct lidar_priv *priv = snd_soc_card_get_drvdata(card);
	unsigned int channel = ucontrol->value.enumerated.item[0];
	int ret = 0;

	if (channel > LIDAR_CHANNEL_RIGHT)
		return -EINVAL;

	guard(mutex)(&priv->lock);
	if (channel == priv->channel)
		return 0;
	if (priv->route == LIDAR_OUTPUT_SPEAKER)
		ret = lidar_codec_ctl(card, "DAC Data Path", NULL,
				      lidar_channel_path[channel]);
	if (ret)
		return ret;
	priv->channel = channel;

	return 1;
}

static const char * const lidar_output_route_text[] = {
	[LIDAR_OUTPUT_SPEAKER] = "Speaker",
	[LIDAR_OUTPUT_LINE] = "Line Out",
};

static SOC_ENUM_SINGLE_EXT_DECL(lidar_output_route_enum,
				lidar_output_route_text);

static const char * const lidar_speaker_channel_text[] = {
	[LIDAR_CHANNEL_MIX] = "Mix",
	[LIDAR_CHANNEL_LEFT] = "Left",
	[LIDAR_CHANNEL_RIGHT] = "Right",
};

static SOC_ENUM_SINGLE_EXT_DECL(lidar_speaker_channel_enum,
				lidar_speaker_channel_text);

static const struct snd_kcontrol_new lidar_controls[] = {
	SOC_ENUM_EXT("Output Route", lidar_output_route_enum,
		     lidar_output_route_get, lidar_output_route_put),
	SOC_ENUM_EXT("Speaker Channel", lidar_speaker_channel_enum,
		     lidar_speaker_channel_get, lidar_speaker_channel_put),
};

/*
 * The 3.5 mm jack doubles as line input. On retail hardware Fire OS takes
 * it in two steps: the DAC's MFP4 output turns the jack towards the ADC
 * inputs IN1_L/IN1_R (low: towards the headphone drivers), then GPIO109
 * low connects the jack (high: disconnected, the Speaker route's state).
 * The same order here: MFP4 first, the jack last, and on the way back the
 * jack is disconnected before MFP4 drops. With the Line Out route the jack
 * is the output and the line input stays off, so a capture records silence.
 */
static int lidar_line_in_event(struct snd_soc_dapm_widget *w,
			       struct snd_kcontrol *kcontrol, int event)
{
	struct snd_soc_card *card = snd_soc_dapm_to_card(w->dapm);
	struct lidar_priv *priv = snd_soc_card_get_drvdata(card);
	struct snd_soc_component *dac = lidar_dac(card);
	bool on = SND_SOC_DAPM_EVENT_ON(event);

	if (!dac)
		return -ENODEV;
	if (!on)
		gpiod_set_value_cansleep(priv->mux_gpio, 1);
	snd_soc_component_update_bits(dac, AIC32X4_MISOCTL,
				      AIC32X4_MFP4_GPIO_OUT_HIGH,
				      on ? AIC32X4_MFP4_GPIO_OUT_HIGH : 0);
	if (on)
		gpiod_set_value_cansleep(priv->mux_gpio, 0);

	return 0;
}

static const struct snd_soc_dapm_widget lidar_widgets[] = {
	SND_SOC_DAPM_SPK("Speaker", lidar_amp_event),
	SND_SOC_DAPM_LINE("Line Out", NULL),
	SND_SOC_DAPM_LINE("Line In", lidar_line_in_event),
};

static const struct snd_soc_dapm_route lidar_routes[] = {
	/* As on Amazon's firmware: line-out drivers for the speaker, headphone drivers for the jack */
	{"Speaker", NULL, "LOL"},
	{"Speaker", NULL, "LOR"},
	{"Line Out", NULL, "HPL"},
	{"Line Out", NULL, "HPR"},
	/*
	 * The jack's input is single ended: IN1 against the common mode, which
	 * the codec driver puts on the ADC's negative inputs.
	 */
	{"IN1_L", NULL, "Line In"},
	{"IN1_R", NULL, "Line In"},
	{"CM_L", NULL, "Line In"},
	{"CM_R", NULL, "Line In"},
};

static int lidar_late_probe(struct snd_soc_card *card)
{
	return lidar_apply_route(card, LIDAR_OUTPUT_SPEAKER);
}

/*
 * Line-in levels: IN1 into the ADC input mixers through 10 kOhm as on Fire
 * OS, the ADC fine gain unmuted, the PGA at 12 dB (Fire OS: 6 dB) so a phone
 * at half volume is not much quieter than Bluetooth. They stay ordinary
 * controls. The input mixers are DAPM controls, which exist only from here
 * on, after late_probe.
 */
static void lidar_fixup_controls(struct snd_soc_card *card)
{
	static const struct {
		const char *name;
		long value;
	} line_in[] = {
		{ "IN1_L to Left Mixer Positive Resistor", 1 },	/* 10 kOhm */
		{ "IN1_R to Right Mixer Positive Resistor", 1 },
		{ "Mic PGA Switch", 1 },
		{ "PGA Level Volume", 24 },
		{ "ADCFGA Left Mute Switch", 0 },
		{ "ADCFGA Right Mute Switch", 0 },
	};
	int i, ret;

	for (i = 0; i < ARRAY_SIZE(line_in); i++) {
		ret = lidar_codec_ctl(card, line_in[i].name, NULL, line_in[i].value);
		if (ret)
			dev_warn(card->dev, "cannot set %s: %d\n",
				 line_in[i].name, ret);
	}
}

/*
 * The crossover coefficients are designed for 48 kHz; at other rates its
 * corners move (at 16 kHz the tweeter high-pass would drop to about 1 kHz),
 * so playback runs at 48 kHz only. Line-in capture shares the I2S bus and
 * with it the rate.
 */
static int lidar_i2s_fe_startup(struct snd_pcm_substream *substream)
{
	return snd_pcm_hw_constraint_single(substream->runtime,
					    SNDRV_PCM_HW_PARAM_RATE, 48000);
}

static const struct snd_soc_ops lidar_i2s_fe_ops = {
	.startup = lidar_i2s_fe_startup,
};

/*
 * The codec always gets the full rate master clock of the sample rate
 * family, 512 fs at 48 kHz. Playback and capture set the same clocks.
 */
static int lidar_i2s_hw_params(struct snd_pcm_substream *substream,
			       struct snd_pcm_hw_params *params)
{
	struct snd_soc_pcm_runtime *rtd = snd_soc_substream_to_rtd(substream);
	unsigned int mclk = params_rate(params) % 8000 ? 22579200 : 24576000;
	int ret;

	ret = snd_soc_dai_set_sysclk(snd_soc_rtd_to_cpu(rtd, 0), 0, mclk,
				     SND_SOC_CLOCK_OUT);
	if (ret)
		return ret;

	return snd_soc_dai_set_sysclk(snd_soc_rtd_to_codec(rtd, 0), 0, mclk,
				      SND_SOC_CLOCK_IN);
}

static const struct snd_soc_ops lidar_i2s_ops = {
	.hw_params = lidar_i2s_hw_params,
};

/*
 * The ADCs share the data line of one TDM frame in DSP mode B, each of them
 * sending its stereo pair in the next two slots. They are clocked from the
 * bit clock and launch data on its rising edge, which is the inverted bit
 * clock polarity in ASoC terms, while the TDM input of the SoC samples with
 * its default polarity.
 */
static int lidar_mic_init(struct snd_soc_pcm_runtime *rtd)
{
	unsigned int slots = 2 * rtd->dai_link->num_codecs;
	struct snd_soc_dai *codec_dai;
	int i, ret;

	ret = snd_soc_dai_set_fmt(snd_soc_rtd_to_cpu(rtd, 0),
				  SND_SOC_DAIFMT_DSP_B | SND_SOC_DAIFMT_NB_NF |
				  SND_SOC_DAIFMT_BP_FP);
	if (ret)
		return ret;

	for_each_rtd_codec_dais(rtd, i, codec_dai) {
		unsigned int mask = 0x3 << (2 * i);

		ret = snd_soc_dai_set_fmt(codec_dai, SND_SOC_DAIFMT_DSP_B |
					  SND_SOC_DAIFMT_IB_NF |
					  SND_SOC_DAIFMT_BC_FC);
		if (ret)
			return ret;

		ret = snd_soc_dai_set_tdm_slot(codec_dai, mask, mask, slots,
					       LIDAR_MIC_SLOT_WIDTH);
		if (ret)
			return ret;
	}

	return 0;
}

/* The TDM frame layout is fixed by the ADCs, there is no conversion. */
static int lidar_mic_fe_startup(struct snd_pcm_substream *substream)
{
	struct snd_soc_pcm_runtime *rtd = snd_soc_substream_to_rtd(substream);
	struct snd_soc_dai_link *mic_link = &rtd->card->dai_link[DAI_LINK_MIC];
	struct snd_pcm_runtime *runtime = substream->runtime;
	int ret;

	ret = snd_pcm_hw_constraint_single(runtime, SNDRV_PCM_HW_PARAM_CHANNELS,
					   2 * mic_link->num_codecs);
	if (ret < 0)
		return ret;

	ret = snd_pcm_hw_constraint_mask64(runtime, SNDRV_PCM_HW_PARAM_FORMAT,
					   SNDRV_PCM_FMTBIT_S32_LE);
	if (ret < 0)
		return ret;

	return 0;
}

static const struct snd_soc_ops lidar_mic_fe_ops = {
	.startup = lidar_mic_fe_startup,
};

SND_SOC_DAILINK_DEFS(playback,
		     DAILINK_COMP_ARRAY(COMP_CPU("DL1")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));
SND_SOC_DAILINK_DEFS(mic_capture,
		     DAILINK_COMP_ARRAY(COMP_CPU("TDM_IN")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));
SND_SOC_DAILINK_DEFS(awb_capture,
		     DAILINK_COMP_ARRAY(COMP_CPU("AWB")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));
SND_SOC_DAILINK_DEFS(linein_capture,
		     DAILINK_COMP_ARRAY(COMP_CPU("VUL")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));

SND_SOC_DAILINK_DEFS(i2s,
		     DAILINK_COMP_ARRAY(COMP_CPU("I2S")),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));
SND_SOC_DAILINK_DEFS(mic,
		     DAILINK_COMP_ARRAY(COMP_CPU("TDM_IN_IO")),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));
SND_SOC_DAILINK_DEFS(dl_loopback,
		     DAILINK_COMP_ARRAY(COMP_CPU("DL Input")),
		     DAILINK_COMP_ARRAY(COMP_DUMMY()),
		     DAILINK_COMP_ARRAY(COMP_EMPTY()));

static struct snd_soc_dai_link lidar_dai_links[] = {
	/* Front End DAI links */
	[DAI_LINK_DL1_PLAYBACK] = {
		.name = "DL1_FE",
		.stream_name = "Playback",
		.id = DAI_LINK_DL1_PLAYBACK,
		.trigger = {
			SND_SOC_DPCM_TRIGGER_POST,
			SND_SOC_DPCM_TRIGGER_POST
		},
		.dynamic = 1,
		.playback_only = 1,
		.dpcm_merged_format = 1,
		.dpcm_merged_rate = 1,
		.ops = &lidar_i2s_fe_ops,
		SND_SOC_DAILINK_REG(playback),
	},
	[DAI_LINK_MIC_CAPTURE] = {
		.name = "TDM_IN_FE",
		.stream_name = "Microphone Capture",
		.id = DAI_LINK_MIC_CAPTURE,
		/* Start the memory interface before the TDM input feeds it. */
		.trigger = {
			SND_SOC_DPCM_TRIGGER_PRE,
			SND_SOC_DPCM_TRIGGER_PRE
		},
		.dynamic = 1,
		.capture_only = 1,
		.dpcm_merged_format = 1,
		.dpcm_merged_rate = 1,
		.ops = &lidar_mic_fe_ops,
		SND_SOC_DAILINK_REG(mic_capture),
	},
	[DAI_LINK_AWB_CAPTURE] = {
		.name = "AWB_FE",
		.stream_name = "Playback Reference Capture",
		.id = DAI_LINK_AWB_CAPTURE,
		.trigger = {
			SND_SOC_DPCM_TRIGGER_POST,
			SND_SOC_DPCM_TRIGGER_POST
		},
		.dynamic = 1,
		.capture_only = 1,
		SND_SOC_DAILINK_REG(awb_capture),
	},
	[DAI_LINK_LINEIN_CAPTURE] = {
		.name = "VUL_FE",
		.stream_name = "Line In Capture",
		.id = DAI_LINK_LINEIN_CAPTURE,
		.trigger = {
			SND_SOC_DPCM_TRIGGER_POST,
			SND_SOC_DPCM_TRIGGER_POST
		},
		.dynamic = 1,
		.capture_only = 1,
		.dpcm_merged_format = 1,
		.dpcm_merged_rate = 1,
		.ops = &lidar_i2s_fe_ops,
		SND_SOC_DAILINK_REG(linein_capture),
	},
	/* Back End DAI links */
	[DAI_LINK_I2S] = {
		.name = "I2S_BE",
		.id = DAI_LINK_I2S,
		.no_pcm = 1,
		.dai_fmt = SND_SOC_DAIFMT_I2S | SND_SOC_DAIFMT_NB_NF |
			   SND_SOC_DAIFMT_CBC_CFC,
		.ops = &lidar_i2s_ops,
		SND_SOC_DAILINK_REG(i2s),
	},
	[DAI_LINK_MIC] = {
		.name = "TDM_IN_BE",
		.id = DAI_LINK_MIC,
		.no_pcm = 1,
		.capture_only = 1,
		.init = lidar_mic_init,
		SND_SOC_DAILINK_REG(mic),
	},
	[DAI_LINK_DL_LOOPBACK] = {
		.name = "DL_BE",
		.id = DAI_LINK_DL_LOOPBACK,
		.no_pcm = 1,
		.capture_only = 1,
		SND_SOC_DAILINK_REG(dl_loopback),
	},
};

static struct snd_soc_card lidar_card = {
	.name = "amazon-lidar",
	.owner = THIS_MODULE,
	.dai_link = lidar_dai_links,
	.num_links = ARRAY_SIZE(lidar_dai_links),
	.controls = lidar_controls,
	.num_controls = ARRAY_SIZE(lidar_controls),
	.dapm_widgets = lidar_widgets,
	.num_dapm_widgets = ARRAY_SIZE(lidar_widgets),
	.dapm_routes = lidar_routes,
	.num_dapm_routes = ARRAY_SIZE(lidar_routes),
	.late_probe = lidar_late_probe,
	.fixup_controls = lidar_fixup_controls,
};

static void lidar_put_node(void *data)
{
	of_node_put(data);
}

static void lidar_put_codecs(void *data)
{
	struct snd_soc_card *card = data;

	snd_soc_of_put_dai_link_codecs(&card->dai_link[DAI_LINK_I2S]);
	snd_soc_of_put_dai_link_codecs(&card->dai_link[DAI_LINK_MIC]);
}

static int lidar_parse_codecs(struct device *dev, const char *name,
			      struct snd_soc_dai_link *link)
{
	struct device_node *link_node __free(device_node) =
		of_get_child_by_name(dev->of_node, name);
	struct device_node *codec_node __free(device_node) =
		of_get_child_by_name(link_node, "codec");
	int ret;

	if (!codec_node)
		return dev_err_probe(dev, -EINVAL, "missing %s codec node\n",
				     name);

	ret = snd_soc_of_get_dai_link_codecs(dev, codec_node, link);
	if (ret)
		return dev_err_probe(dev, ret, "failed to get %s codecs\n",
				     name);

	return 0;
}

static int lidar_probe(struct platform_device *pdev)
{
	struct snd_soc_card *card = &lidar_card;
	struct device *dev = &pdev->dev;
	struct device_node *platform_node;
	struct snd_soc_dai_link *link;
	struct lidar_priv *priv;
	int i, ret;

	platform_node = of_parse_phandle(dev->of_node, "mediatek,platform", 0);
	if (!platform_node)
		return dev_err_probe(dev, -EINVAL,
				     "missing mediatek,platform property\n");

	/* The DAI links refer to the node for as long as the card exists. */
	ret = devm_add_action_or_reset(dev, lidar_put_node, platform_node);
	if (ret)
		return ret;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	ret = devm_mutex_init(dev, &priv->lock);
	if (ret)
		return ret;

	priv->amp_gpio = devm_gpiod_get(dev, "amp-enable", GPIOD_OUT_LOW);
	if (IS_ERR(priv->amp_gpio))
		return dev_err_probe(dev, PTR_ERR(priv->amp_gpio),
				     "failed to get amplifier enable GPIO\n");

	/* The output route control starts out as "Speaker". */
	priv->mux_gpio = devm_gpiod_get(dev, "dac-mux", GPIOD_OUT_HIGH);
	if (IS_ERR(priv->mux_gpio))
		return dev_err_probe(dev, PTR_ERR(priv->mux_gpio),
				     "failed to get DAC mux GPIO\n");

	card->dev = dev;
	snd_soc_card_set_drvdata(card, priv);

	for_each_card_prelinks(card, i, link) {
		link->cpus->of_node = platform_node;
		link->platforms->of_node = platform_node;
	}

	ret = devm_add_action(dev, lidar_put_codecs, card);
	if (ret)
		return ret;

	ret = lidar_parse_codecs(dev, "speaker-dai-link",
				 &card->dai_link[DAI_LINK_I2S]);
	if (ret)
		return ret;

	link = &card->dai_link[DAI_LINK_MIC];
	ret = lidar_parse_codecs(dev, "mic-dai-link", link);
	if (ret)
		return ret;

	if (link->num_codecs > LIDAR_MIC_MAX_CODECS)
		return dev_err_probe(dev, -EINVAL, "too many microphone ADCs\n");

	return devm_snd_soc_register_card(dev, card);
}

static const struct of_device_id lidar_dt_match[] = {
	{ .compatible = "amazon,lidar-sound" },
	{ }
};
MODULE_DEVICE_TABLE(of, lidar_dt_match);

static struct platform_driver lidar_driver = {
	.driver = {
		.name = "mt8516-amazon-lidar",
		.of_match_table = lidar_dt_match,
		.pm = &snd_soc_pm_ops,
	},
	.probe = lidar_probe,
};
module_platform_driver(lidar_driver);

MODULE_DESCRIPTION("Amazon Echo Plus (2nd generation) ALSA SoC machine driver");
MODULE_LICENSE("GPL");
