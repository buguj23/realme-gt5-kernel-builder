// SPDX-License-Identifier: GPL-2.0-only
/*
 * Synaptics TouchComm v1 SPI touchscreen driver (S3910)
 * for realme GT5 (RMX3820 / SM8550).
 */

#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/input.h>
#include <linux/input/mt.h>
#include <linux/interrupt.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/regulator/consumer.h>
#include <linux/spi/spi.h>
#include <linux/unaligned.h>

#define TCM_V1_MARKER			0xa5
#define TCM_V1_STATUS_OK		0x01
#define TCM_V1_REPORT_IDENTIFY		0x10
#define TCM_V1_REPORT_TOUCH		0x11

#define TCM_CMD_IDENTIFY		0x02
#define TCM_CMD_ENABLE_REPORT		0x05
#define TCM_CMD_GET_APP_INFO		0x20
#define TCM_CMD_GET_TOUCH_REPORT_CFG	0x25

#define TOUCH_END			0x00
#define TOUCH_FOREACH_ACTIVE_OBJECT	0x01
#define TOUCH_FOREACH_OBJECT		0x02
#define TOUCH_FOREACH_END		0x03
#define TOUCH_PAD_TO_NEXT_BYTE		0x04
#define TOUCH_OBJECT_N_INDEX		0x06
#define TOUCH_OBJECT_N_CLASSIFICATION	0x07
#define TOUCH_OBJECT_N_X_POSITION	0x08
#define TOUCH_OBJECT_N_Y_POSITION	0x09
#define TOUCH_OBJECT_N_X_WIDTH		0x0b
#define TOUCH_OBJECT_N_Y_WIDTH		0x0c

#define TCM_MAX_XFER_LEN		256
#define TCM_MAX_CFG_LEN			128
#define TCM_MAX_SLOTS			10

struct syna_tcm_spi {
	struct spi_device *spi;
	struct input_dev *input;
	struct gpio_desc *reset_gpio;
	struct regulator_bulk_data supplies[2];
	struct mutex lock;

	u16 max_x;
	u16 max_y;
	u16 max_objects;

	u8 report_cfg[TCM_MAX_CFG_LEN];
	u16 report_cfg_len;

	u8 tx_buf[TCM_MAX_XFER_LEN];
	u8 rx_buf[TCM_MAX_XFER_LEN];
};

static u32 tcm_get_bits(const u8 *buf, u32 bit_offset, u32 num_bits, u32 total_bytes)
{
	u32 val = 0;
	u32 i;

	for (i = 0; i < num_bits; i++) {
		u32 pos = bit_offset + i;
		u32 byte_idx = pos >> 3;
		u32 bit_idx = pos & 7;

		if (byte_idx >= total_bytes)
			break;
		if (buf[byte_idx] & BIT(bit_idx))
			val |= BIT(i);
	}
	return val;
}

static int tcm_spi_read_packet(struct syna_tcm_spi *ts, u8 *code_out,
			       u8 *payload_out, u16 *len_out, u16 max_payload)
{
	struct spi_transfer xfer = {
		.tx_buf = ts->tx_buf,
		.rx_buf = ts->rx_buf,
		.len = TCM_MAX_XFER_LEN,
	};
	int ret, i, marker_idx = -1;
	u16 plen;

	memset(ts->tx_buf, 0x00, TCM_MAX_XFER_LEN);
	ret = spi_sync_transfer(ts->spi, &xfer, 1);
	if (ret < 0)
		return ret;

	for (i = 0; i < 16; i++) {
		if (ts->rx_buf[i] == TCM_V1_MARKER) {
			marker_idx = i;
			break;
		}
	}
	if (marker_idx < 0 || marker_idx + 4 > TCM_MAX_XFER_LEN)
		return -EAGAIN;

	*code_out = ts->rx_buf[marker_idx + 1];
	plen = get_unaligned_le16(&ts->rx_buf[marker_idx + 2]);
	if (plen > TCM_MAX_XFER_LEN - marker_idx - 4)
		plen = TCM_MAX_XFER_LEN - marker_idx - 4;
	if (plen > max_payload)
		plen = max_payload;

	if (payload_out && plen > 0)
		memcpy(payload_out, &ts->rx_buf[marker_idx + 4], plen);
	*len_out = plen;

	return 0;
}

static int tcm_spi_command(struct syna_tcm_spi *ts, u8 cmd,
			   const u8 *cmd_payload, u16 cmd_len,
			   u8 *resp_buf, u16 *resp_len, u16 max_resp)
{
	struct spi_transfer xfer = {
		.tx_buf = ts->tx_buf,
		.rx_buf = ts->rx_buf,
		.len = 3 + cmd_len,
	};
	u8 code = 0;
	u16 plen = 0;
	int ret, tries;

	if (3 + cmd_len > TCM_MAX_XFER_LEN)
		return -EINVAL;

	ts->tx_buf[0] = cmd;
	put_unaligned_le16(cmd_len, &ts->tx_buf[1]);
	if (cmd_len && cmd_payload)
		memcpy(&ts->tx_buf[3], cmd_payload, cmd_len);

	ret = spi_sync_transfer(ts->spi, &xfer, 1);
	if (ret < 0)
		return ret;

	for (tries = 0; tries < 10; tries++) {
		msleep(20);
		ret = tcm_spi_read_packet(ts, &code, resp_buf, &plen, max_resp);
		if (ret == 0 && code == TCM_V1_STATUS_OK) {
			if (resp_len)
				*resp_len = plen;
			return 0;
		}
	}

	dev_warn(&ts->spi->dev, "TCM cmd 0x%02x failed (last code=0x%02x, ret=%d)\n",
		 cmd, code, ret);
	return -EIO;
}

static void tcm_parse_touch_report(struct syna_tcm_spi *ts, const u8 *data, u16 len)
{
	const u8 *cfg = ts->report_cfg;
	u16 cfg_len = ts->report_cfg_len;
	u32 bit_pos = 0;
	u32 total_bits = (u32)len * 8;
	int i = 0;
	int loop_start = -1;
	bool active_loop = false;

	if (!cfg_len || !len)
		return;

	/* Parse header fields before FOREACH_* */
	while (i < cfg_len) {
		u8 code = cfg[i++];

		if (code == TOUCH_END)
			return;
		if (code == TOUCH_PAD_TO_NEXT_BYTE) {
			bit_pos = ALIGN(bit_pos, 8);
			continue;
		}
		if (code == TOUCH_FOREACH_ACTIVE_OBJECT || code == TOUCH_FOREACH_OBJECT) {
			loop_start = i;
			active_loop = (code == TOUCH_FOREACH_ACTIVE_OBJECT);
			break;
		}
		if (i >= cfg_len)
			return;
		bit_pos += cfg[i++];
	}

	if (loop_start < 0)
		return;

	/* Compute bit length of one object record */
	u32 obj_bits = 0;
	int loop_end = loop_start;

	for (i = loop_start; i < cfg_len; ) {
		u8 code = cfg[i++];

		if (code == TOUCH_FOREACH_END || code == TOUCH_END) {
			loop_end = i - 1;
			break;
		}
		if (code == TOUCH_PAD_TO_NEXT_BYTE) {
			obj_bits = ALIGN(obj_bits, 8);
			continue;
		}
		if (i >= cfg_len)
			break;
		obj_bits += cfg[i++];
	}

	if (!obj_bits)
		return;

	int obj_num = 0;

	while (bit_pos + obj_bits <= total_bits && obj_num < ts->max_objects) {
		u32 idx = obj_num;
		u32 cls = 0;
		u32 x = 0, y = 0, xw = 0, yw = 0;

		for (i = loop_start; i < loop_end; ) {
			u8 code = cfg[i++];
			u8 bits;
			u32 val;

			if (code == TOUCH_PAD_TO_NEXT_BYTE) {
				bit_pos = ALIGN(bit_pos, 8);
				continue;
			}
			bits = cfg[i++];
			val = tcm_get_bits(data, bit_pos, bits, len);
			bit_pos += bits;

			switch (code) {
			case TOUCH_OBJECT_N_INDEX:
				idx = val;
				break;
			case TOUCH_OBJECT_N_CLASSIFICATION:
				cls = val;
				break;
			case TOUCH_OBJECT_N_X_POSITION:
				x = val;
				break;
			case TOUCH_OBJECT_N_Y_POSITION:
				y = val;
				break;
			case TOUCH_OBJECT_N_X_WIDTH:
				xw = val;
				break;
			case TOUCH_OBJECT_N_Y_WIDTH:
				yw = val;
				break;
			default:
				break;
			}
		}

		if (idx < ts->max_objects && cls >= 1 && cls <= 5) {
			input_mt_slot(ts->input, idx);
			input_mt_report_slot_state(ts->input, MT_TOOL_FINGER, true);
			input_report_abs(ts->input, ABS_MT_POSITION_X, min_t(u32, x, ts->max_x));
			input_report_abs(ts->input, ABS_MT_POSITION_Y, min_t(u32, y, ts->max_y));
			input_report_abs(ts->input, ABS_MT_TOUCH_MAJOR, max(xw, yw));
			input_report_abs(ts->input, ABS_MT_TOUCH_MINOR, min(xw, yw));
		}

		obj_num++;
		if (!active_loop && obj_num >= ts->max_objects)
			break;
	}

	input_mt_sync_frame(ts->input);
	input_sync(ts->input);
}

static irqreturn_t syna_tcm_spi_irq(int irq, void *data)
{
	struct syna_tcm_spi *ts = data;
	u8 payload[TCM_MAX_XFER_LEN];
	u8 code = 0;
	u16 plen = 0;
	int ret;

	mutex_lock(&ts->lock);
	ret = tcm_spi_read_packet(ts, &code, payload, &plen, sizeof(payload));
	mutex_unlock(&ts->lock);

	if (ret == 0 && code == TCM_V1_REPORT_TOUCH)
		tcm_parse_touch_report(ts, payload, plen);

	return IRQ_HANDLED;
}

static void syna_tcm_spi_power_off(void *data)
{
	struct syna_tcm_spi *ts = data;

	gpiod_set_value_cansleep(ts->reset_gpio, 1);
	regulator_bulk_disable(ARRAY_SIZE(ts->supplies), ts->supplies);
}

static int syna_tcm_spi_probe(struct spi_device *spi)
{
	struct device *dev = &spi->dev;
	struct syna_tcm_spi *ts;
	u8 resp[TCM_MAX_XFER_LEN];
	u16 resp_len = 0;
	u8 report_id = TCM_V1_REPORT_TOUCH;
	char part_num[17] = { 0 };
	int ret;

	ts = devm_kzalloc(dev, sizeof(*ts), GFP_KERNEL);
	if (!ts)
		return -ENOMEM;

	ts->spi = spi;
	mutex_init(&ts->lock);
	spi_set_drvdata(spi, ts);

	spi->mode = SPI_MODE_0;
	spi->bits_per_word = 8;
	if (!spi->max_speed_hz || spi->max_speed_hz > 10000000)
		spi->max_speed_hz = 4000000;
	ret = spi_setup(spi);
	if (ret < 0)
		return ret;

	ts->supplies[0].supply = "vddio";
	ts->supplies[1].supply = "avdd";
	ret = devm_regulator_bulk_get(dev, ARRAY_SIZE(ts->supplies), ts->supplies);
	if (ret < 0)
		return dev_err_probe(dev, ret, "Failed to get touch supplies\n");

	ts->reset_gpio = devm_gpiod_get(dev, "reset", GPIOD_OUT_HIGH);
	if (IS_ERR(ts->reset_gpio))
		return dev_err_probe(dev, PTR_ERR(ts->reset_gpio),
				     "Failed to get reset-gpios\n");

	ret = regulator_bulk_enable(ARRAY_SIZE(ts->supplies), ts->supplies);
	if (ret < 0)
		return ret;

	ret = devm_add_action_or_reset(dev, syna_tcm_spi_power_off, ts);
	if (ret < 0)
		return ret;

	/* Hardware reset pulse: LOW 20ms -> HIGH 150ms */
	gpiod_set_value_cansleep(ts->reset_gpio, 1);
	msleep(20);
	gpiod_set_value_cansleep(ts->reset_gpio, 0);
	msleep(150);

	/* Drain initial boot IDENTIFY report and query explicit CMD_IDENTIFY */
	{
		u8 boot_code = 0;
		u16 boot_len = 0;

		tcm_spi_read_packet(ts, &boot_code, resp, &boot_len, sizeof(resp));
	}

	ret = tcm_spi_command(ts, TCM_CMD_IDENTIFY, NULL, 0, resp, &resp_len, sizeof(resp));
	if (ret < 0 || resp_len < 24)
		return dev_err_probe(dev, -ENODEV, "Synaptics TCM IDENTIFY failed\n");

	memcpy(part_num, &resp[2], 16);
	dev_info(dev, "Synaptics TCM v%u mode=%u part='%s' build=%u\n",
		 resp[0], resp[1], part_num, get_unaligned_le32(&resp[18]));

	ret = tcm_spi_command(ts, TCM_CMD_GET_APP_INFO, NULL, 0, resp, &resp_len, sizeof(resp));
	if (ret < 0 || resp_len < 38)
		return dev_err_probe(dev, -ENODEV, "Failed to read TCM app info\n");

	ts->max_x = get_unaligned_le16(&resp[32]);
	ts->max_y = get_unaligned_le16(&resp[34]);
	ts->max_objects = get_unaligned_le16(&resp[36]);
	if (ts->max_x < 100 || ts->max_y < 100) {
		ts->max_x = 12399;
		ts->max_y = 27719;
	}
	if (!ts->max_objects || ts->max_objects > TCM_MAX_SLOTS)
		ts->max_objects = TCM_MAX_SLOTS;

	dev_info(dev, "Touch resolution: %ux%u, max_objects=%u\n",
		 ts->max_x + 1, ts->max_y + 1, ts->max_objects);

	ret = tcm_spi_command(ts, TCM_CMD_GET_TOUCH_REPORT_CFG, NULL, 0,
			      ts->report_cfg, &ts->report_cfg_len, TCM_MAX_CFG_LEN);
	if (ret < 0)
		return dev_err_probe(dev, ret, "Failed to read touch report config\n");

	/* Enable touch report 0x11 */
	tcm_spi_command(ts, TCM_CMD_ENABLE_REPORT, &report_id, 1,
			resp, &resp_len, sizeof(resp));

	ts->input = devm_input_allocate_device(dev);
	if (!ts->input)
		return -ENOMEM;

	ts->input->name = "Synaptics S3910 TouchComm SPI";
	ts->input->id.bustype = BUS_SPI;
	ts->input->dev.parent = dev;

	input_set_abs_params(ts->input, ABS_MT_POSITION_X, 0, ts->max_x, 0, 0);
	input_set_abs_params(ts->input, ABS_MT_POSITION_Y, 0, ts->max_y, 0, 0);
	input_set_abs_params(ts->input, ABS_MT_TOUCH_MAJOR, 0, 4095, 0, 0);
	input_set_abs_params(ts->input, ABS_MT_TOUCH_MINOR, 0, 4095, 0, 0);

	ret = input_mt_init_slots(ts->input, ts->max_objects,
				  INPUT_MT_DIRECT | INPUT_MT_DROP_UNUSED);
	if (ret < 0)
		return ret;

	ret = input_register_device(ts->input);
	if (ret < 0)
		return ret;

	ret = devm_request_threaded_irq(dev, spi->irq, NULL, syna_tcm_spi_irq,
					IRQF_ONESHOT, dev_name(dev), ts);
	if (ret < 0)
		return dev_err_probe(dev, ret, "Failed to request touch IRQ %d\n", spi->irq);

	return 0;
}

static const struct spi_device_id syna_tcm_spi_id[] = {
	{ "s3910-tcm-spi", 0 },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(spi, syna_tcm_spi_id);

static const struct of_device_id syna_tcm_spi_of_match[] = {
	{ .compatible = "syna,s3910-tcm-spi" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, syna_tcm_spi_of_match);

static struct spi_driver syna_tcm_spi_driver = {
	.driver = {
		.name = "synaptics-tcm-spi",
		.of_match_table = syna_tcm_spi_of_match,
	},
	.id_table = syna_tcm_spi_id,
	.probe = syna_tcm_spi_probe,
};
module_spi_driver(syna_tcm_spi_driver);

MODULE_AUTHOR("RMX3820 Mainline Port");
MODULE_DESCRIPTION("Synaptics S3910 TouchComm v1 SPI touchscreen driver");
MODULE_LICENSE("GPL");
