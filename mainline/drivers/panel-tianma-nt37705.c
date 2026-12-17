// SPDX-License-Identifier: GPL-2.0-only
/*
 * Tianma NT37705 1240x2772 DSC Command Mode AMOLED DSI panel driver
 * for realme GT5 (RMX3820 / zonda-A).
 *
 * Init sequence, Pixelworks Iris X7 ABYP power-up, DSC 1.1 SCR v1 parameters
 * (slice_per_pkt = 2), and 60/90/120/144 Hz timings extracted from stock
 * RMX3820 DTB (qcom,mdss_dsi_oplus_zonda_tianma_nt37705_1240_2772_dsc_cmd).
 */

#include <linux/backlight.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/regulator/consumer.h>
#include <linux/spinlock.h>

#include <drm/display/drm_dsc.h>
#include <drm/display/drm_dsc_helper.h>
#include <drm/drm_connector.h>
#include <drm/drm_crtc.h>
#include <drm/drm_mipi_dsi.h>
#include <drm/drm_modes.h>
#include <drm/drm_panel.h>
#include <drm/drm_probe_helper.h>

#include <video/mipi_display.h>

#define IRIS_1W_PULSE_DELAY_US		56
#define IRIS_1W_CMD_DELAY_US		10
#define IRIS_1W_END_DELAY_US		230
#define IRIS_1W_POWER_DOWN_SYS_PULSES	4

struct tianma_nt37705 {
	struct drm_panel panel;
	struct mipi_dsi_device *dsi;
	struct drm_connector *connector;
	struct drm_dsc_config dsc;
	struct gpio_desc *reset_gpio;
	struct gpio_desc *vout_gpio;
	struct gpio_desc *iris_vdd09_gpio;
	struct gpio_desc *iris_vdd18_gpio;
	struct gpio_desc *iris_reset_gpio;
	struct gpio_desc *iris_wakeup_gpio;
	struct regulator_bulk_data supplies[4];
	spinlock_t iris_lock;
	bool prepared;
	bool enabled;
};

static inline struct tianma_nt37705 *to_tianma_nt37705(struct drm_panel *panel)
{
	return container_of(panel, struct tianma_nt37705, panel);
}

static void iris_send_one_wire_pulses(struct tianma_nt37705 *ctx, int count)
{
	unsigned long flags;
	int i;

	if (!ctx->iris_wakeup_gpio)
		return;

	spin_lock_irqsave(&ctx->iris_lock, flags);
	for (i = 0; i < count; i++) {
		gpiod_set_value(ctx->iris_wakeup_gpio, 1);
		udelay(IRIS_1W_PULSE_DELAY_US);
		gpiod_set_value(ctx->iris_wakeup_gpio, 0);
		udelay(IRIS_1W_PULSE_DELAY_US);
	}
	udelay(IRIS_1W_CMD_DELAY_US);
	spin_unlock_irqrestore(&ctx->iris_lock, flags);

	udelay(IRIS_1W_END_DELAY_US);
}

static void iris_enable_abyp(struct tianma_nt37705 *ctx)
{
	if (!ctx->iris_reset_gpio)
		return;

	if (ctx->iris_vdd09_gpio)
		gpiod_set_value_cansleep(ctx->iris_vdd09_gpio, 1);
	if (ctx->iris_vdd18_gpio)
		gpiod_set_value_cansleep(ctx->iris_vdd18_gpio, 1);
	if (ctx->iris_wakeup_gpio)
		gpiod_set_value_cansleep(ctx->iris_wakeup_gpio, 0);

	usleep_range(5000, 6000);

	/* Stock iris_reset_chip(): LOW 1ms -> HIGH, defaults to ABYP */
	gpiod_set_value_cansleep(ctx->iris_reset_gpio, 0);
	usleep_range(1000, 1500);
	gpiod_set_value_cansleep(ctx->iris_reset_gpio, 1);
	usleep_range(25000, 26000);

	/* Stock iris_sleep_abyp_power_down(): 4 pulses -> low-power ABYP */
	iris_send_one_wire_pulses(ctx, IRIS_1W_POWER_DOWN_SYS_PULSES);
	usleep_range(2000, 3000);
}

static void iris_disable(struct tianma_nt37705 *ctx)
{
	if (ctx->iris_reset_gpio)
		gpiod_set_value_cansleep(ctx->iris_reset_gpio, 0);
	if (ctx->iris_vdd18_gpio)
		gpiod_set_value_cansleep(ctx->iris_vdd18_gpio, 0);
	if (ctx->iris_vdd09_gpio)
		gpiod_set_value_cansleep(ctx->iris_vdd09_gpio, 0);
}

static void tianma_nt37705_reset(struct tianma_nt37705 *ctx)
{
	/* Stock qcom,mdss-dsi-reset-sequence = <1 2 0 2 1 20> (GPIO_ACTIVE_LOW) */
	gpiod_set_value_cansleep(ctx->reset_gpio, 0);
	usleep_range(2000, 3000);
	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	usleep_range(2000, 3000);
	gpiod_set_value_cansleep(ctx->reset_gpio, 0);
	usleep_range(20000, 21000);
}

static int tianma_nt37705_get_vrefresh(struct tianma_nt37705 *ctx)
{
	struct drm_connector *conn = ctx->connector;
	int vrefresh = 60;

	if (conn && conn->state && conn->state->crtc && conn->state->crtc->state) {
		int v = drm_mode_vrefresh(&conn->state->crtc->state->mode);

		if (v >= 55 && v <= 150)
			vrefresh = v;
	}

	return vrefresh;
}

static void tianma_nt37705_apply_refresh_rate(struct mipi_dsi_multi_context *dsi_ctx,
					      int vrefresh)
{
	if (vrefresh >= 135) {
		/* 144 Hz (timing@sa_fhd_144) */
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x00);
		mipi_dsi_msleep(dsi_ctx, 12);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xbe, 0x47);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xa8);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xb0);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x30);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6d, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x35, 0x00, 0x00, 0x00, 0x00);

		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x02);
		mipi_dsi_msleep(dsi_ctx, 10);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xbe, 0x47);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xa8);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x22, 0x22);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xb0);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x22, 0x22, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x32);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6d, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x35, 0x00, 0x00, 0x00, 0x00);
	} else if (vrefresh >= 110) {
		/* 120 Hz (timing@fhd_sdc_120) */
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x00);
		mipi_dsi_msleep(dsi_ctx, 12);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xbe, 0x47);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xa8);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xb0);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x30);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6d, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x35, 0x00, 0x00, 0x00, 0x00);
	} else if (vrefresh >= 80) {
		/* 90 Hz (timing@sa_fhd_90) */
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x00);
		mipi_dsi_msleep(dsi_ctx, 12);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xbe, 0x47);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xa8);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xb0);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x30);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6d, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x35, 0x00, 0x00, 0x00, 0x00);

		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x01);
		mipi_dsi_msleep(dsi_ctx, 12);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xbe, 0x47);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xa8);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x11, 0x11);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xb0);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x11, 0x11, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x31);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6d, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x35, 0x00, 0x00, 0x00, 0x00);
	} else {
		/* 60 Hz (timing@sa_fhd_60) */
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x00);
		mipi_dsi_msleep(dsi_ctx, 17);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xbe, 0x47);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xa8);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6f, 0xb0);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0xba, 0x00, 0x00, 0x00, 0x00);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x2f, 0x30);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x6d, 0x01);
		mipi_dsi_dcs_write_seq_multi(dsi_ctx, 0x35, 0x00, 0x00, 0x00, 0x01);
	}
}

static int tianma_nt37705_on(struct tianma_nt37705 *ctx, int vrefresh)
{
	struct mipi_dsi_device *dsi = ctx->dsi;
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = dsi };

	dsi->mode_flags |= MIPI_DSI_MODE_LPM;

	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x07);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xb4, 0xc0, 0x80, 0x80, 0x80, 0x80,
				     0x50, 0x80, 0x80, 0x80, 0x80, 0x80, 0x50, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x02);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xbe, 0x49, 0x4c);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x07);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xb5, 0x4e);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xb5, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x2c);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xb5, 0x03);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x81);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x19);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfb, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x05);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfe, 0x34);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x1a);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf4, 0x55);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x83);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x12);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfe, 0x41);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x5f, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x26, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x26, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x17, 0x10);
	mipi_dsi_dcs_set_column_address_multi(&dsi_ctx, 0, 1240 - 1);
	mipi_dsi_dcs_set_page_address_multi(&dsi_ctx, 0, 2772 - 1);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x2f, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x44, 0x00, 0x00);
	/* Keep brightness at 0 during prepare so uninitialized GRAM never flashes */
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x51, 0x00, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x04);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x51, 0x00, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x53, 0x20);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x90, 0x03, 0x03);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x91, 0xab, 0x28, 0x00, 0x0c, 0xf2,
				     0x00, 0x02, 0x85, 0x01, 0x0f, 0x00, 0x08,
				     0x0a, 0xe9, 0x07, 0x5f, 0x10, 0xf0);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x81);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x24);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfb, 0x00, 0x03, 0x04, 0x55, 0x77,
				     0x77, 0x77, 0x99, 0x9d, 0x00, 0x00, 0x06,
				     0x88, 0x9a, 0xbb, 0xbc, 0xde, 0xef, 0xf0, 0x11);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x81);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x0e);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf5, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x0f);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfc, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x09);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfc, 0xfc, 0xf0);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x0a);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf6, 0x70, 0x70, 0x70);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x0e);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf6, 0x60);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x11);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf8, 0x01, 0x8e);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x2d);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf8, 0x00, 0xfc);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x01);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x1f, 0x06);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x81);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x1e);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfb, 0x0f);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x83);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x12);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfe, 0x41);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x19);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf2, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xff, 0xaa, 0x55, 0xa5, 0x81);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x02);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf9, 0x04);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x5a, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x01);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xd2, 0x00, 0x00, 0x00, 0x00, 0x15);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x05);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xd2, 0x01, 0x00, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x0e);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xd2, 0x02, 0x00, 0x10, 0x05, 0x88);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xe4, 0x80, 0x00, 0x00, 0x00, 0x00,
				     0x00, 0x00, 0x00, 0x00, 0x33);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x0a);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xe4, 0x80, 0x00, 0x00, 0x10, 0x00, 0x53);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x01);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x6f, 0x0e);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xd2, 0x02, 0x00, 0x10, 0x05, 0x82);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xf0, 0x55, 0xaa, 0x52, 0x08, 0x01);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xc3, 0xdd, 0x06, 0x22, 0x15, 0xf9,
				     0x00, 0x06, 0x20, 0x15, 0xff, 0x00, 0x03,
				     0xe7, 0x16, 0x06, 0x2b, 0x1d, 0x03, 0xe7,
				     0x16, 0x06, 0x2b, 0x1d, 0x03, 0xe7, 0x16,
				     0x06, 0x2b, 0x1d, 0x03, 0xe7, 0x16, 0x06,
				     0x2b, 0x1d, 0x03, 0xe7, 0x16, 0x06, 0x2b, 0x1d);

	mipi_dsi_dcs_exit_sleep_mode_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 120);

	tianma_nt37705_apply_refresh_rate(&dsi_ctx, vrefresh);

	/* Display On (0x29) & backlight are deferred to enable() after DPU streams frame 0 */
	return dsi_ctx.accum_err;
}

static int tianma_nt37705_prepare(struct drm_panel *panel)
{
	struct tianma_nt37705 *ctx = to_tianma_nt37705(panel);
	struct drm_dsc_picture_parameter_set pps;
	u8 pwr_mode = 0, id1 = 0, id2 = 0, id3 = 0;
	int vrefresh = tianma_nt37705_get_vrefresh(ctx);
	int ret;

	ret = regulator_bulk_enable(ARRAY_SIZE(ctx->supplies), ctx->supplies);
	if (ret < 0)
		return ret;

	/* Bring up Pixelworks Iris X7 bridge in Analog Bypass (ABYP) mode */
	iris_enable_abyp(ctx);

	if (ctx->vout_gpio)
		gpiod_set_value_cansleep(ctx->vout_gpio, 1);

	usleep_range(5000, 6000);
	tianma_nt37705_reset(ctx);

	ret = tianma_nt37705_on(ctx, vrefresh);
	if (ret < 0) {
		gpiod_set_value_cansleep(ctx->reset_gpio, 1);
		iris_disable(ctx);
		regulator_bulk_disable(ARRAY_SIZE(ctx->supplies), ctx->supplies);
		return ret;
	}

	drm_dsc_pps_payload_pack(&pps, &ctx->dsc);
	ret = mipi_dsi_picture_parameter_set(ctx->dsi, &pps);
	if (ret < 0)
		dev_warn(&ctx->dsi->dev, "failed to transmit PPS: %d\n", ret);
	dev_info(&ctx->dsi->dev, "DSC PPS (%dHz, spp=%u): fl_bpg=%u nfl=0x%04x slice=0x%04x dec=%u inc=%u\n",
		 vrefresh, ctx->dsi->dsc_slice_per_pkt,
		 ctx->dsc.first_line_bpg_offset, ctx->dsc.nfl_bpg_offset,
		 ctx->dsc.slice_bpg_offset, ctx->dsc.initial_dec_delay,
		 ctx->dsc.scale_increment_interval);

	ret = mipi_dsi_compression_mode(ctx->dsi, true);
	if (ret < 0)
		dev_warn(&ctx->dsi->dev, "failed to enable compression mode: %d\n", ret);

	/* Hardware readback check through Iris X7 ABYP -> NT37705 */
	mipi_dsi_dcs_read(ctx->dsi, MIPI_DCS_GET_POWER_MODE, &pwr_mode, 1);
	mipi_dsi_dcs_read(ctx->dsi, 0xda, &id1, 1);
	mipi_dsi_dcs_read(ctx->dsi, 0xdb, &id2, 1);
	mipi_dsi_dcs_read(ctx->dsi, 0xdc, &id3, 1);
	dev_info(&ctx->dsi->dev, "NT37705 readback: pwr=0x%02x id=%02x:%02x:%02x\n",
		 pwr_mode, id1, id2, id3);

	ctx->dsi->mode_flags &= ~MIPI_DSI_MODE_LPM;
	ctx->prepared = true;

	return 0;
}

static int tianma_nt37705_enable(struct drm_panel *panel)
{
	struct tianma_nt37705 *ctx = to_tianma_nt37705(panel);
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi };

	/* Allow DPU to flush the first valid compressed frame into panel GRAM */
	usleep_range(20000, 22000);

	ctx->dsi->mode_flags &= ~MIPI_DSI_MODE_LPM;
	mipi_dsi_dcs_set_display_on_multi(&dsi_ctx);
	ctx->enabled = true;

	return dsi_ctx.accum_err;
}

static int tianma_nt37705_disable(struct drm_panel *panel)
{
	struct tianma_nt37705 *ctx = to_tianma_nt37705(panel);
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi };

	ctx->enabled = false;
	ctx->dsi->mode_flags &= ~MIPI_DSI_MODE_LPM;
	mipi_dsi_dcs_set_display_off_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 10);

	return dsi_ctx.accum_err;
}

static int tianma_nt37705_unprepare(struct drm_panel *panel)
{
	struct tianma_nt37705 *ctx = to_tianma_nt37705(panel);
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi };

	ctx->prepared = false;
	ctx->dsi->mode_flags &= ~MIPI_DSI_MODE_LPM;
	mipi_dsi_dcs_enter_sleep_mode_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 120);

	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	if (ctx->vout_gpio)
		gpiod_set_value_cansleep(ctx->vout_gpio, 0);
	iris_disable(ctx);
	regulator_bulk_disable(ARRAY_SIZE(ctx->supplies), ctx->supplies);

	return 0;
}

static const struct drm_display_mode tianma_nt37705_modes[] = {
	/* 1240x2772 @ 60Hz (timing@sa_fhd_60, preferred default) */
	{
		.clock = (1240 + 64 + 8 + 48) * (2772 + 2 + 2 + 8) * 60 / 1000,
		.hdisplay = 1240,
		.hsync_start = 1240 + 64,
		.hsync_end = 1240 + 64 + 8,
		.htotal = 1240 + 64 + 8 + 48,
		.vdisplay = 2772,
		.vsync_start = 2772 + 2,
		.vsync_end = 2772 + 2 + 2,
		.vtotal = 2772 + 2 + 2 + 8,
		.width_mm = 70,
		.height_mm = 156,
		.type = DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED,
	},
	/* 1240x2772 @ 90Hz (timing@sa_fhd_90) */
	{
		.clock = (1240 + 64 + 8 + 49) * (2772 + 2 + 2 + 8) * 90 / 1000,
		.hdisplay = 1240,
		.hsync_start = 1240 + 64,
		.hsync_end = 1240 + 64 + 8,
		.htotal = 1240 + 64 + 8 + 49,
		.vdisplay = 2772,
		.vsync_start = 2772 + 2,
		.vsync_end = 2772 + 2 + 2,
		.vtotal = 2772 + 2 + 2 + 8,
		.width_mm = 70,
		.height_mm = 156,
		.type = DRM_MODE_TYPE_DRIVER,
	},
	/* 1240x2772 @ 120Hz (timing@fhd_sdc_120) */
	{
		.clock = (1240 + 4 + 4 + 4) * (2772 + 2 + 2 + 2) * 120 / 1000,
		.hdisplay = 1240,
		.hsync_start = 1240 + 4,
		.hsync_end = 1240 + 4 + 4,
		.htotal = 1240 + 4 + 4 + 4,
		.vdisplay = 2772,
		.vsync_start = 2772 + 2,
		.vsync_end = 2772 + 2 + 2,
		.vtotal = 2772 + 2 + 2 + 2,
		.width_mm = 70,
		.height_mm = 156,
		.type = DRM_MODE_TYPE_DRIVER,
	},
	/* 1240x2772 @ 144Hz (timing@sa_fhd_144) */
	{
		.clock = (1240 + 64 + 8 + 48) * (2772 + 2 + 2 + 8) * 144 / 1000,
		.hdisplay = 1240,
		.hsync_start = 1240 + 64,
		.hsync_end = 1240 + 64 + 8,
		.htotal = 1240 + 64 + 8 + 48,
		.vdisplay = 2772,
		.vsync_start = 2772 + 2,
		.vsync_end = 2772 + 2 + 2,
		.vtotal = 2772 + 2 + 2 + 8,
		.width_mm = 70,
		.height_mm = 156,
		.type = DRM_MODE_TYPE_DRIVER,
	},
};

static int tianma_nt37705_get_modes(struct drm_panel *panel,
				    struct drm_connector *connector)
{
	struct tianma_nt37705 *ctx = to_tianma_nt37705(panel);
	int i, count = 0;

	ctx->connector = connector;
	connector->display_info.width_mm = tianma_nt37705_modes[0].width_mm;
	connector->display_info.height_mm = tianma_nt37705_modes[0].height_mm;

	for (i = 0; i < ARRAY_SIZE(tianma_nt37705_modes); i++) {
		struct drm_display_mode *mode;

		mode = drm_mode_duplicate(connector->dev, &tianma_nt37705_modes[i]);
		if (!mode)
			return -ENOMEM;

		drm_mode_set_name(mode);
		drm_mode_probed_add(connector, mode);
		count++;
	}

	return count;
}

static const struct drm_panel_funcs tianma_nt37705_funcs = {
	.prepare = tianma_nt37705_prepare,
	.enable = tianma_nt37705_enable,
	.disable = tianma_nt37705_disable,
	.unprepare = tianma_nt37705_unprepare,
	.get_modes = tianma_nt37705_get_modes,
};

static int tianma_nt37705_bl_update_status(struct backlight_device *bl)
{
	struct mipi_dsi_device *dsi = bl_get_data(bl);
	struct tianma_nt37705 *ctx = mipi_dsi_get_drvdata(dsi);
	u16 brightness = backlight_get_brightness(bl);
	u8 payload[2] = { (brightness >> 8) & 0xff, brightness & 0xff };
	int ret;

	if (!ctx || !ctx->prepared)
		return 0;

	dsi->mode_flags &= ~MIPI_DSI_MODE_LPM;
	ret = mipi_dsi_dcs_write(dsi, MIPI_DCS_SET_DISPLAY_BRIGHTNESS,
				 payload, sizeof(payload));
	if (ret < 0)
		return ret;

	return 0;
}

static const struct backlight_ops tianma_nt37705_bl_ops = {
	.update_status = tianma_nt37705_bl_update_status,
};

static struct backlight_device *
tianma_nt37705_create_backlight(struct mipi_dsi_device *dsi)
{
	struct device *dev = &dsi->dev;
	const struct backlight_properties props = {
		.type = BACKLIGHT_RAW,
		.brightness = 0x666,
		.max_brightness = 0xdbb,
	};

	return devm_backlight_device_register(dev, dev_name(dev), dev, dsi,
					      &tianma_nt37705_bl_ops, &props);
}

static int tianma_nt37705_probe(struct mipi_dsi_device *dsi)
{
	struct device *dev = &dsi->dev;
	struct tianma_nt37705 *ctx;
	int ret;

	ctx = devm_drm_panel_alloc(dev, struct tianma_nt37705, panel,
				   &tianma_nt37705_funcs,
				   DRM_MODE_CONNECTOR_DSI);
	if (IS_ERR(ctx))
		return PTR_ERR(ctx);

	ctx->supplies[0].supply = "vddio";
	ctx->supplies[1].supply = "vci";
	ctx->supplies[2].supply = "vdd";
	ctx->supplies[3].supply = "avdd";
	ret = devm_regulator_bulk_get(dev, ARRAY_SIZE(ctx->supplies), ctx->supplies);
	if (ret < 0)
		return dev_err_probe(dev, ret, "Failed to get regulators\n");

	ctx->reset_gpio = devm_gpiod_get(dev, "reset", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->reset_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->reset_gpio),
				     "Failed to get reset-gpios\n");

	ctx->vout_gpio = devm_gpiod_get_optional(dev, "vout", GPIOD_OUT_HIGH);
	if (IS_ERR(ctx->vout_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->vout_gpio),
				     "Failed to get vout-gpios\n");

	spin_lock_init(&ctx->iris_lock);
	ctx->iris_vdd09_gpio = devm_gpiod_get_optional(dev, "iris-vdd09", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->iris_vdd09_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->iris_vdd09_gpio),
				     "Failed to get iris-vdd09-gpios\n");

	ctx->iris_vdd18_gpio = devm_gpiod_get_optional(dev, "iris-vdd18", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->iris_vdd18_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->iris_vdd18_gpio),
				     "Failed to get iris-vdd18-gpios\n");

	ctx->iris_reset_gpio = devm_gpiod_get_optional(dev, "iris-reset", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->iris_reset_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->iris_reset_gpio),
				     "Failed to get iris-reset-gpios\n");

	ctx->iris_wakeup_gpio = devm_gpiod_get_optional(dev, "iris-wakeup", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->iris_wakeup_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->iris_wakeup_gpio),
				     "Failed to get iris-wakeup-gpios\n");

	ctx->dsi = dsi;
	mipi_dsi_set_drvdata(dsi, ctx);

	dsi->lanes = 4;
	dsi->format = MIPI_DSI_FMT_RGB888;
	dsi->mode_flags = MIPI_DSI_MODE_LPM | MIPI_DSI_CLOCK_NON_CONTINUOUS;

	ctx->dsc.dsc_version_major = 1;
	ctx->dsc.dsc_version_minor = 1;
	ctx->dsc.slice_height = 12;
	ctx->dsc.slice_width = 620;
	ctx->dsc.slice_count = 2;
	ctx->dsc.bits_per_component = 10;
	ctx->dsc.bits_per_pixel = 8 << 4;
	ctx->dsc.block_pred_enable = true;
	ctx->dsc.first_line_bpg_offset = 15;
	dsi->dsc = &ctx->dsc;
	dsi->dsc_slice_per_pkt = 2;

	ctx->panel.prepare_prev_first = true;
	ctx->panel.backlight = tianma_nt37705_create_backlight(dsi);
	if (IS_ERR(ctx->panel.backlight))
		return dev_err_probe(dev, PTR_ERR(ctx->panel.backlight),
				     "Failed to create backlight\n");

	drm_panel_add(&ctx->panel);

	ret = mipi_dsi_attach(dsi);
	if (ret < 0) {
		dev_err(dev, "Failed to attach to DSI host: %d\n", ret);
		drm_panel_remove(&ctx->panel);
		return ret;
	}

	return 0;
}

static void tianma_nt37705_remove(struct mipi_dsi_device *dsi)
{
	struct tianma_nt37705 *ctx = mipi_dsi_get_drvdata(dsi);
	int ret;

	ret = mipi_dsi_detach(dsi);
	if (ret < 0)
		dev_err(&dsi->dev, "Failed to detach DSI host: %d\n", ret);

	drm_panel_remove(&ctx->panel);
}

static const struct of_device_id tianma_nt37705_of_match[] = {
	{ .compatible = "tianma,nt37705" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, tianma_nt37705_of_match);

static struct mipi_dsi_driver tianma_nt37705_driver = {
	.probe = tianma_nt37705_probe,
	.remove = tianma_nt37705_remove,
	.driver = {
		.name = "panel-tianma-nt37705",
		.of_match_table = tianma_nt37705_of_match,
	},
};
module_mipi_dsi_driver(tianma_nt37705_driver);

MODULE_AUTHOR("RMX3820 Mainline Port");
MODULE_DESCRIPTION("Tianma NT37705 1240x2772 DSC CMD AMOLED DSI panel driver");
MODULE_LICENSE("GPL");
