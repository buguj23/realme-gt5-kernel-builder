// SPDX-License-Identifier: GPL-2.0-only
/*
 * NXP TFA9873 Smart Amplifier (non-DSP / I2S-TDM mode) ALSA SoC codec driver
 *
 * Adapted for realme GT5 (RMX3820 / zonda-A) dual stereo TFA9873N1B (rev 0x0b73)
 * with factory tuning derived from stock /odm/firmware/tfa98xx.cnt and
 * reference non-DSP driver architecture from linux_device_nothing_galaga.
 */

#include <linux/bitfield.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/i2c.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/regmap.h>
#include <linux/regulator/consumer.h>
#include <sound/pcm.h>
#include <sound/pcm_params.h>
#include <sound/soc.h>
#include <sound/tlv.h>

#define TFA9873_REG_SYS_CTRL0		0x00
#define TFA9873_PWDN			BIT(0)
#define TFA9873_I2CR			BIT(1)
#define TFA9873_AMPE			BIT(3)
#define TFA9873_DCA			BIT(4)

#define TFA9873_REG_SYS_CTRL1		0x01
#define TFA9873_MANSCONF		BIT(2)

#define TFA9873_REG_AUD_CTRL		0x02
#define TFA9873_AUDFS_MASK		GENMASK(3, 0)
#define TFA9873_FRACTDEL_MASK		GENMASK(10, 5)

#define TFA9873_REG_REV			0x03
#define TFA9873_REG_CLK_CTRL		0x04
#define TFA9873_FSSYNCEN		BIT(8)

#define TFA9873_REG_KEY1		0x0f
#define TFA9873_REG_STATUS0		0x10
#define TFA9873_REG_STATUS1		0x11

#define TFA9873_REG_TDM_CFG0		0x20
#define TFA9873_TDME			BIT(0)
#define TFA9873_TDMSLOTS_MASK		GENMASK(4, 1)
#define TFA9873_TDMCLINV		BIT(6)
#define TFA9873_TDMFSPOL		BIT(11)
#define TFA9873_TDMNBCK_MASK		GENMASK(15, 12)

#define TFA9873_REG_TDM_CFG1		0x21
#define TFA9873_TDMSLLN_MASK		GENMASK(8, 4)
#define TFA9873_TDMDEL			BIT(14)

#define TFA9873_REG_TDM_CFG2		0x22
#define TFA9873_TDMSSIZE_MASK		GENMASK(6, 2)
#define TFA9873_TDMTXUS0_MASK		GENMASK(10, 9)

#define TFA9873_REG_TDM_CFG3		0x23
#define TFA9873_TDMSPKE			BIT(0)
#define TFA9873_TDMSPK_S1		BIT(1)
#define TFA9873_TDMCSE			BIT(3)
#define TFA9873_TDMVSE			BIT(4)

#define TFA9873_REG_TDM_CFG6		0x26
#define TFA9873_REG_TDM_CFG7		0x27

#define TFA9873_REG_SPK_GAIN		0x5f
#define TFA9873_TDMSPKG_MASK		GENMASK(9, 6)
#define TFA9873_REG_LNMODE		0x62
#define TFA9873_REG_TDMSRC		0x68
#define TFA9873_REG_CURCOMP		0x6f
#define TFA9873_REG_DCDC_CTRL0		0x70
#define TFA9873_REG_DCDC_CTRL1		0x71
#define TFA9873_REG_DCDC_CTRL3		0x73
#define TFA9873_REG_DCDC_CTRL4		0x74
#define TFA9873_REG_DCDC_CTRL5		0x75
#define TFA9873_REG_DCDC_CTRL6		0x76
#define TFA9873_REG_KEY2		0xa0
#define TFA9873_REG_KEY2_SEED		0xfb

/* Conservative initial speaker attenuation (-9 dB) without ADSP protection */
#define TFA9873_SAFE_INIT_GAIN		9

struct tfa9873_priv {
	struct regmap *regmap;
	struct gpio_desc *reset_gpio;
	struct regulator *vdd;
	struct device *dev;
	u32 channel;
	u16 rev;
};

static const struct regmap_config tfa9873_regmap_config = {
	.reg_bits = 8,
	.val_bits = 16,
	.max_register = 0xff,
	.val_format_endian = REGMAP_ENDIAN_BIG,
	.cache_type = REGCACHE_NONE,
};

static int tfa9873_unlock_keys(struct tfa9873_priv *tfa)
{
	unsigned int seed = 0;
	int ret;

	ret = regmap_write(tfa->regmap, TFA9873_REG_KEY1, 0x5a6b);
	if (ret)
		return ret;
	ret = regmap_read(tfa->regmap, TFA9873_REG_KEY2_SEED, &seed);
	if (ret)
		return ret;
	return regmap_write(tfa->regmap, TFA9873_REG_KEY2, (seed ^ 0x005a) & 0xffff);
}

static int tfa9873_apply_init(struct tfa9873_priv *tfa)
{
	static const struct reg_sequence rev_0a73[] = {
		{ 0x02, 0x0628 }, { 0x4c, 0x00e9 }, { 0x52, 0x17d0 },
		{ 0x56, 0x0011 }, { 0x58, 0x0200 }, { 0x59, 0x0001 },
		{ 0x5f, 0x0180 }, { 0x61, 0x0183 }, { 0x63, 0x055a },
		{ 0x65, 0x0542 }, { 0x6f, 0x00a3 }, { 0x70, 0xa3fb },
		{ 0x71, 0x007e }, { 0x83, 0x009a }, { 0x84, 0x0211 },
		{ 0x85, 0x0382 }, { 0x8c, 0x0210 }, { 0xd5, 0x0000 },
	};
	static const struct reg_sequence rev_0b73[] = {
		{ 0x02, 0x0628 }, { 0x61, 0x0183 }, { 0x63, 0x005a },
		{ 0x6f, 0x0082 }, { 0x70, 0xa3eb }, { 0x71, 0x107e },
		{ 0x73, 0x0187 }, { 0x83, 0x071c }, { 0x85, 0x0380 },
		{ 0xd5, 0x004d },
	};
	int ret;

	ret = tfa9873_unlock_keys(tfa);
	if (ret)
		return ret;

	if (tfa->rev == 0x0a73)
		ret = regmap_multi_reg_write(tfa->regmap, rev_0a73, ARRAY_SIZE(rev_0a73));
	else if (tfa->rev == 0x0b73)
		ret = regmap_multi_reg_write(tfa->regmap, rev_0b73, ARRAY_SIZE(rev_0b73));
	if (ret)
		return ret;

	/* Stock RMX3820 audio clock & fractional delay (48 kHz) */
	regmap_update_bits(tfa->regmap, TFA9873_REG_AUD_CTRL,
			   TFA9873_AUDFS_MASK | TFA9873_FRACTDEL_MASK | BIT(4),
			   FIELD_PREP(TFA9873_AUDFS_MASK, 8) |
			   FIELD_PREP(TFA9873_FRACTDEL_MASK, 0x31));
	regmap_update_bits(tfa->regmap, TFA9873_REG_CLK_CTRL,
			   TFA9873_FSSYNCEN, TFA9873_FSSYNCEN);

	/* TDM/I2S defaults: 2 slots, Philips I2S; bit width refined in hw_params() */
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG0,
			   TFA9873_TDME | TFA9873_TDMSLOTS_MASK | TFA9873_TDMCLINV |
			   TFA9873_TDMFSPOL | TFA9873_TDMNBCK_MASK,
			   TFA9873_TDME | FIELD_PREP(TFA9873_TDMSLOTS_MASK, 1) |
			   TFA9873_TDMFSPOL | FIELD_PREP(TFA9873_TDMNBCK_MASK, 1));
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG1,
			   TFA9873_TDMSLLN_MASK | TFA9873_TDMDEL,
			   FIELD_PREP(TFA9873_TDMSLLN_MASK, 15) | TFA9873_TDMDEL);
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG2,
			   TFA9873_TDMSSIZE_MASK | TFA9873_TDMTXUS0_MASK,
			   FIELD_PREP(TFA9873_TDMSSIZE_MASK, 15));
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG3,
			   TFA9873_TDMSPKE | TFA9873_TDMSPK_S1 |
			   TFA9873_TDMCSE | TFA9873_TDMVSE,
			   TFA9873_TDMSPKE | TFA9873_TDMSPK_S1 | TFA9873_TDMCSE);

	/* Stereo slot mapping from stock RMX3820 tfa98xx.cnt (0x34=ch0 Left, 0x35=ch1 Right) */
	if (tfa->channel == 1) {
		regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG6, 0xf0ff, 0x1001);
		regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG7, 0x000f, 0x0000);
	} else {
		regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG6, 0xf0ff, 0x0010);
		regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG7, 0x000f, 0x0001);
	}
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDMSRC, 0x007f,
			   0x3 | (1 << 3) | (2 << 5));

	/* Stock RMX3820 DCDC & analog tuning (with conservative safe initial gain) */
	regmap_update_bits(tfa->regmap, 0x54, GENMASK(11, 10), FIELD_PREP(GENMASK(11, 10), 3));
	regmap_update_bits(tfa->regmap, 0x59, BIT(0), BIT(0));
	regmap_update_bits(tfa->regmap, 0x65, GENMASK(5, 0), 1);
	regmap_update_bits(tfa->regmap, TFA9873_REG_CURCOMP, BIT(5), 0);
	regmap_update_bits(tfa->regmap, 0x85, BIT(1), 0);
	regmap_update_bits(tfa->regmap, 0x87, BIT(9), 0);
	regmap_update_bits(tfa->regmap, 0xf9, BIT(1), BIT(1));

	regmap_update_bits(tfa->regmap, TFA9873_REG_SPK_GAIN,
			   TFA9873_TDMSPKG_MASK,
			   FIELD_PREP(TFA9873_TDMSPKG_MASK, TFA9873_SAFE_INIT_GAIN));
	regmap_update_bits(tfa->regmap, TFA9873_REG_LNMODE, GENMASK(15, 14),
			   FIELD_PREP(GENMASK(15, 14), 1));
	regmap_update_bits(tfa->regmap, TFA9873_REG_DCDC_CTRL0, GENMASK(3, 0), 0xa);
	regmap_update_bits(tfa->regmap, TFA9873_REG_DCDC_CTRL1, GENMASK(13, 12),
			   FIELD_PREP(GENMASK(13, 12), 1));
	regmap_update_bits(tfa->regmap, TFA9873_REG_DCDC_CTRL3, GENMASK(8, 7),
			   FIELD_PREP(GENMASK(8, 7), 3));
	regmap_update_bits(tfa->regmap, TFA9873_REG_DCDC_CTRL4, GENMASK(8, 4),
			   FIELD_PREP(GENMASK(8, 4), 0xa));
	regmap_update_bits(tfa->regmap, TFA9873_REG_DCDC_CTRL5, GENMASK(12, 8),
			   FIELD_PREP(GENMASK(12, 8), 0x10));
	regmap_update_bits(tfa->regmap, TFA9873_REG_DCDC_CTRL6, GENMASK(14, 9),
			   FIELD_PREP(GENMASK(14, 9), 0x2e));

	/* Mark I2C configuration valid, stay powered down until playback */
	regmap_update_bits(tfa->regmap, TFA9873_REG_SYS_CTRL1,
			   TFA9873_MANSCONF, TFA9873_MANSCONF);
	return regmap_update_bits(tfa->regmap, TFA9873_REG_SYS_CTRL0,
				  TFA9873_PWDN | TFA9873_AMPE | TFA9873_DCA,
				  TFA9873_PWDN);
}

static int tfa9873_hw_params(struct snd_pcm_substream *substream,
			     struct snd_pcm_hw_params *params,
			     struct snd_soc_dai *dai)
{
	struct tfa9873_priv *tfa = snd_soc_component_get_drvdata(dai->component);
	unsigned int rate = params_rate(params);
	int width = snd_pcm_format_physical_width(params_format(params));
	u32 audfs, nbck, slot_bits;

	switch (rate) {
	case 32000:
		audfs = 6;
		break;
	case 44100:
		audfs = 7;
		break;
	case 48000:
	default:
		audfs = 8;
		break;
	}

	if (width <= 16) {
		nbck = 1;	/* 32 BCLKs/FS (2 x 16-bit) */
		slot_bits = 15;
	} else {
		nbck = 2;	/* 64 BCLKs/FS (2 x 32-bit) */
		slot_bits = 31;
	}

	regmap_update_bits(tfa->regmap, TFA9873_REG_AUD_CTRL,
			   TFA9873_AUDFS_MASK, FIELD_PREP(TFA9873_AUDFS_MASK, audfs));
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG0,
			   TFA9873_TDME | TFA9873_TDMNBCK_MASK,
			   TFA9873_TDME | FIELD_PREP(TFA9873_TDMNBCK_MASK, nbck));
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG1,
			   TFA9873_TDMSLLN_MASK,
			   FIELD_PREP(TFA9873_TDMSLLN_MASK, slot_bits));
	regmap_update_bits(tfa->regmap, TFA9873_REG_TDM_CFG2,
			   TFA9873_TDMSSIZE_MASK,
			   FIELD_PREP(TFA9873_TDMSSIZE_MASK, slot_bits));

	return 0;
}

static int tfa9873_mute_stream(struct snd_soc_dai *dai, int mute, int direction)
{
	struct tfa9873_priv *tfa = snd_soc_component_get_drvdata(dai->component);

	if (direction != SNDRV_PCM_STREAM_PLAYBACK)
		return 0;

	if (mute) {
		return regmap_update_bits(tfa->regmap, TFA9873_REG_SYS_CTRL0,
					  TFA9873_PWDN | TFA9873_AMPE | TFA9873_DCA,
					  TFA9873_PWDN);
	}

	regmap_update_bits(tfa->regmap, TFA9873_REG_SYS_CTRL1,
			   TFA9873_MANSCONF | GENMASK(1, 0), TFA9873_MANSCONF);
	{
		unsigned int st0 = 0, st1 = 0, c0 = 0;
		int ret;

		ret = regmap_update_bits(tfa->regmap, TFA9873_REG_SYS_CTRL0,
					 TFA9873_PWDN | TFA9873_AMPE | TFA9873_DCA,
					 TFA9873_AMPE | TFA9873_DCA);
		msleep(15);
		regmap_read(tfa->regmap, TFA9873_REG_SYS_CTRL0, &c0);
		regmap_read(tfa->regmap, TFA9873_REG_STATUS0, &st0);
		regmap_read(tfa->regmap, TFA9873_REG_STATUS1, &st1);
		dev_info(tfa->dev, "unmute ch%u: ctrl0=0x%04x st0=0x%04x st1=0x%04x\n",
			 tfa->channel, c0, st0, st1);
		return ret;
	}
}

static const struct snd_soc_dai_ops tfa9873_dai_ops = {
	.hw_params = tfa9873_hw_params,
	.mute_stream = tfa9873_mute_stream,
};

static struct snd_soc_dai_driver tfa9873_dai = {
	.name = "tfa9873-hifi",
	.playback = {
		.stream_name = "Playback",
		.channels_min = 1,
		.channels_max = 2,
		.rates = SNDRV_PCM_RATE_32000 | SNDRV_PCM_RATE_44100 |
			 SNDRV_PCM_RATE_48000,
		.formats = SNDRV_PCM_FMTBIT_S16_LE | SNDRV_PCM_FMTBIT_S24_LE |
			   SNDRV_PCM_FMTBIT_S32_LE,
	},
	.ops = &tfa9873_dai_ops,
};

static const DECLARE_TLV_DB_SCALE(tfa9873_gain_tlv, -1500, 100, 0);

static const struct snd_kcontrol_new tfa9873_controls[] = {
	/* TDMSPKG: 0 = max gain, 15 = min gain (invert=1 for natural volume) */
	SOC_SINGLE_TLV("Speaker Playback Volume", TFA9873_REG_SPK_GAIN,
		       6, 15, 1, tfa9873_gain_tlv),
};

static const struct snd_soc_dapm_widget tfa9873_dapm_widgets[] = {
	SND_SOC_DAPM_OUTPUT("OUT"),
};

static const struct snd_soc_dapm_route tfa9873_dapm_routes[] = {
	{ "OUT", NULL, "Playback" },
};

static const struct snd_soc_component_driver tfa9873_component_driver = {
	.controls = tfa9873_controls,
	.num_controls = ARRAY_SIZE(tfa9873_controls),
	.dapm_widgets = tfa9873_dapm_widgets,
	.num_dapm_widgets = ARRAY_SIZE(tfa9873_dapm_widgets),
	.dapm_routes = tfa9873_dapm_routes,
	.num_dapm_routes = ARRAY_SIZE(tfa9873_dapm_routes),
	.idle_bias_on = 1,
	.use_pmdown_time = 1,
	.endianness = 1,
};

static void tfa9873_regulator_disable(void *data)
{
	regulator_disable(data);
}

static int tfa9873_i2c_probe(struct i2c_client *i2c)
{
	struct device *dev = &i2c->dev;
	struct tfa9873_priv *tfa;
	unsigned int rev = 0;
	int ret;

	tfa = devm_kzalloc(dev, sizeof(*tfa), GFP_KERNEL);
	if (!tfa)
		return -ENOMEM;

	tfa->dev = dev;
	of_property_read_u32(dev->of_node, "tfa,channel", &tfa->channel);

	tfa->vdd = devm_regulator_get_optional(dev, "vdd");
	if (IS_ERR(tfa->vdd)) {
		if (PTR_ERR(tfa->vdd) != -ENODEV)
			return dev_err_probe(dev, PTR_ERR(tfa->vdd),
					     "Failed to get vdd regulator\n");
		tfa->vdd = NULL;
	} else {
		ret = regulator_enable(tfa->vdd);
		if (ret)
			return dev_err_probe(dev, ret, "Failed to enable vdd\n");
		ret = devm_add_action_or_reset(dev, tfa9873_regulator_disable, tfa->vdd);
		if (ret)
			return ret;
		usleep_range(5000, 6000);
	}

	tfa->regmap = devm_regmap_init_i2c(i2c, &tfa9873_regmap_config);
	if (IS_ERR(tfa->regmap))
		return dev_err_probe(dev, PTR_ERR(tfa->regmap),
				     "Failed to allocate regmap\n");

	tfa->reset_gpio = devm_gpiod_get_optional(dev, "reset", GPIOD_OUT_LOW);
	if (IS_ERR(tfa->reset_gpio))
		return dev_err_probe(dev, PTR_ERR(tfa->reset_gpio),
				     "Failed to get reset GPIO\n");

	if (tfa->reset_gpio) {
		gpiod_set_value_cansleep(tfa->reset_gpio, 1);
		usleep_range(10000, 12000);
		gpiod_set_value_cansleep(tfa->reset_gpio, 0);
		usleep_range(10000, 12000);
	}

	ret = regmap_read(tfa->regmap, TFA9873_REG_REV, &rev);
	if (ret)
		return dev_err_probe(dev, ret, "Failed to read TFA9873 revision\n");

	if ((rev & 0xff) != 0x73) {
		dev_err(dev, "Unexpected TFA chip rev 0x%04x (expected xx73)\n", rev);
		return -ENODEV;
	}

	tfa->rev = rev;
	dev_info(dev, "TFA9873 ch%u smart amp detected (rev=0x%04x)\n",
		 tfa->channel, tfa->rev);

	/* Software reset & apply chip/board init */
	regmap_write(tfa->regmap, TFA9873_REG_SYS_CTRL0, TFA9873_I2CR | TFA9873_PWDN);
	usleep_range(2000, 3000);

	ret = tfa9873_apply_init(tfa);
	if (ret)
		return dev_err_probe(dev, ret, "Failed to initialize TFA9873\n");

	i2c_set_clientdata(i2c, tfa);

	return devm_snd_soc_register_component(dev, &tfa9873_component_driver,
					       &tfa9873_dai, 1);
}

static const struct of_device_id tfa9873_of_match[] = {
	{ .compatible = "nxp,tfa9873" },
	{ }
};
MODULE_DEVICE_TABLE(of, tfa9873_of_match);

static const struct i2c_device_id tfa9873_i2c_id[] = {
	{ "tfa9873", 0 },
	{ }
};
MODULE_DEVICE_TABLE(i2c, tfa9873_i2c_id);

static struct i2c_driver tfa9873_i2c_driver = {
	.driver = {
		.name = "tfa9873",
		.of_match_table = tfa9873_of_match,
	},
	.probe = tfa9873_i2c_probe,
	.id_table = tfa9873_i2c_id,
};
module_i2c_driver(tfa9873_i2c_driver);

MODULE_DESCRIPTION("ASoC NXP TFA9873 non-DSP smart amplifier driver");
MODULE_LICENSE("GPL");
