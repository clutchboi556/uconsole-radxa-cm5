// SPDX-License-Identifier: GPL-2.0
/*
 * gpu_inject - conditionally splice the Mali G610 gpu@fb000000 node back into
 * the LIVE device tree on boards where vendor U-Boot's RK3582 OTP fixup deleted
 * it (Radxa CM5 "Lite"). On a full CM5 (RK3588S) the node is already present
 * and panthor binds natively, so we detect that and no-op. Fully reversible.
 */
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_fdt.h>
#include "gpu_dtbo.h"

static int ovcs_id;			/* 0 = overlay not applied */

static int __init gpu_inject_init(void)
{
	struct device_node *np;
	int ret;

	np = of_find_node_by_path("/gpu@fb000000");
	if (np) {
		of_node_put(np);
		pr_info("gpu_inject: /gpu@fb000000 already present (native CM5) - no overlay needed\n");
		return 0;
	}

	ret = of_overlay_fdt_apply(gpu_dtbo, gpu_dtbo_len, &ovcs_id, NULL);
	if (ret) {
		pr_err("gpu_inject: of_overlay_fdt_apply failed: %d\n", ret);
		ovcs_id = 0;
		return ret;
	}
	pr_info("gpu_inject: CM5 Lite detected - GPU node overlay applied (ovcs_id=%d)\n", ovcs_id);
	return 0;
}

static void __exit gpu_inject_exit(void)
{
	int ret;

	if (!ovcs_id)
		return;
	ret = of_overlay_remove(&ovcs_id);
	pr_info("gpu_inject: overlay remove ret=%d\n", ret);
}

module_init(gpu_inject_init);
module_exit(gpu_inject_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Re-inject RK3588 Mali GPU node stripped by U-Boot on RK3582 (CM5 Lite)");
