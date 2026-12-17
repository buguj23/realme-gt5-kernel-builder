// SPDX-License-Identifier: GPL-2.0-only
/*
 * Restore root /compatible on realme GT5 (RMX3820 / SM8550).
 *
 * Stock ABL forces dtbo_b entry 1 overlay onto "/", overwriting root compatible
 * with "qcom,kalama-mtp", "qcom,kalama", "qcom,mtp". Mainline Qualcomm drivers
 * (UBWC config for msm-mdss, qcom_pd_mapper, qseecom, etc.) match "qcom,sm8550".
 *
 * Running at pure_initcall (before of_core_init and all subsystem initcalls),
 * restore "realme,rmx3820" and "qcom,sm8550" onto "/" when our DTBO-isolated
 * DTB (/dtbo-placeholders) is detected.
 */

#include <linux/init.h>
#include <linux/of.h>
#include <linux/slab.h>
#include <linux/string.h>

static int __init rmx3820_fixup_root_compatible(void)
{
	static const char compat[] =
		"realme,rmx3820\0"
		"qcom,sm8550\0"
		"qcom,kalama-mtp\0"
		"qcom,kalama";
	struct device_node *root, *ph;
	struct property *prop;
	int ret;

	if (!of_machine_is_compatible("qcom,kalama"))
		return 0;

	ph = of_find_node_by_path("/dtbo-placeholders");
	if (!ph)
		return 0;
	of_node_put(ph);

	root = of_find_node_by_path("/");
	if (!root)
		return 0;

	prop = kzalloc(sizeof(*prop), GFP_KERNEL);
	if (!prop) {
		of_node_put(root);
		return -ENOMEM;
	}
	prop->name = kstrdup("compatible", GFP_KERNEL);
	prop->length = sizeof(compat);
	prop->value = kmemdup(compat, sizeof(compat), GFP_KERNEL);
	if (!prop->name || !prop->value) {
		kfree(prop->name);
		kfree(prop->value);
		kfree(prop);
		of_node_put(root);
		return -ENOMEM;
	}

	ret = of_update_property(root, prop);
	if (ret) {
		pr_err("rmx3820-dt-fixup: failed to restore root compatible: %d\n", ret);
		kfree(prop->name);
		kfree(prop->value);
		kfree(prop);
	} else {
		pr_info("rmx3820-dt-fixup: restored root compatible to realme,rmx3820 / qcom,sm8550\n");
	}

	of_node_put(root);
	return 0;
}
pure_initcall(rmx3820_fixup_root_compatible);
