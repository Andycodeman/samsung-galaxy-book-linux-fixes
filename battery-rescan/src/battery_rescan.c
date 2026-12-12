// SPDX-License-Identifier: GPL-2.0
/*
 * battery_rescan.c - Rescan hidden ACPI battery (BAT1) and AC adapter (ADP1)
 * on Samsung Galaxy Book laptops cold-booted without the charger connected.
 *
 * Firmware background (verified on Galaxy Book4 Ultra 960XGL, BIOS P11ALX):
 *   On an unplugged cold boot when battery charge is >= ~30% (B1RR >> 8 >= 0x1E)
 *   and EC.LINX != 1, H_EC._REG(3, 1) sets PWRS = 1 and WDC0 = 0x81. While
 *   WDC0 == 0x81 and ACEX != PWRS, both \_SB.ADP1._STA and
 *   \_SB.PC00.LPCB.H_EC.BAT1._STA return 0 during Linux's initial ACPI bus scan,
 *   so Linux leaves them unenumerated (flags.visited == 0) and never binds the
 *   acpi-ac / acpi-battery drivers.
 *
 *   Shortly afterward, samsung-galaxybook's probe evaluates CSFI/CSXI (or EC
 *   query _Q74 fires), calling H_EC.MBFD(1). That clears WDC0, syncs PWRS, and
 *   emits Notify(ADP1, 1) and Notify(BAT1, 1) (Device Check), which Linux
 *   ignores for devices without hotplug scan handlers.
 *
 *   Setting EC.LINX = 1 would bypass WDC0, but also causes H_EC.DNTF to return
 *   early and suppress NVIDIA dGPU power-limit D-notifies (0xD1-0xD5). Keeping
 *   LINX untouched and rescanning only unenumerated ACPI0003/PNP0C0A handles
 *   under acpi_scan_lock preserves dGPU power management and is a zero-cost
 *   no-op when AC/battery are already enumerated.
 */

#include <linux/acpi.h>
#include <linux/atomic.h>
#include <linux/dmi.h>
#include <linux/init.h>
#include <linux/jiffies.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/workqueue.h>

#define DRV_NAME	"battery_rescan"
#define MAX_HANDLES	4
#define MAX_RETRIES	20

#ifdef HAVE_SYSTEM_DFL_WQ
#define RESCAN_WQ	system_dfl_wq
#else
#define RESCAN_WQ	system_wq
#endif

static const struct dmi_system_id galaxybook_dmi_table[] = {
	{
		.ident = "Samsung Electronics laptop",
		.matches = {
			DMI_MATCH(DMI_SYS_VENDOR, "SAMSUNG ELECTRONICS CO., LTD."),
		},
	},
	{ }
};
MODULE_DEVICE_TABLE(dmi, galaxybook_dmi_table);

static const char * const galaxybook_platform_hids[] = {
	"SAM0427",
	"SAM0428",
	"SAM0429",
	"SAM0430",
	"SAMB430",
};

struct tracked_dev {
	acpi_handle handle;
	const char *hid;
	bool notify_installed;
};

static struct tracked_dev tracked[MAX_HANDLES];
static int num_tracked;
static struct delayed_work rescan_work;
static int retries_left = MAX_RETRIES;
static bool mbfd_called;
static atomic_t rescan_done = ATOMIC_INIT(0);

static bool is_galaxybook_platform(void)
{
	size_t i;

	for (i = 0; i < ARRAY_SIZE(galaxybook_platform_hids); i++) {
		if (acpi_dev_present(galaxybook_platform_hids[i], NULL, -1))
			return true;
	}
	return false;
}

static void maybe_call_mbfd(void)
{
	acpi_handle h;
	union acpi_object arg = {
		.type = ACPI_TYPE_INTEGER,
		.integer.value = 1,
	};
	struct acpi_object_list args = {
		.count = 1,
		.pointer = &arg,
	};
	acpi_status st;

	if (mbfd_called)
		return;
	mbfd_called = true;

	if (!acpi_dev_present("SAM0430", NULL, -1))
		return;

	if (ACPI_FAILURE(acpi_get_handle(NULL, "\\_SB.PC00.LPCB.H_EC.MBFD", &h)))
		return;

	st = acpi_evaluate_object(h, NULL, &args, NULL);
	pr_info(DRV_NAME ": evaluated \\_SB.PC00.LPCB.H_EC.MBFD(1): %s\n",
		acpi_format_exception(st));
}

static void rescan_work_fn(struct work_struct *work)
{
	bool any_still_hidden = false;
	int i;

	for (i = 0; i < num_tracked; i++) {
		acpi_handle handle = tracked[i].handle;
		struct acpi_device *adev;
		unsigned long long sta = 0;
		acpi_status status;
		bool already_enumerated;

		acpi_scan_lock_acquire();
		adev = acpi_get_acpi_dev(handle);
		already_enumerated = acpi_device_enumerated(adev);
		acpi_dev_put(adev);

		if (already_enumerated) {
			acpi_scan_lock_release();
			continue;
		}

		status = acpi_evaluate_integer(handle, "_STA", NULL, &sta);
		if (ACPI_FAILURE(status)) {
			pr_warn(DRV_NAME ": %s _STA evaluation failed: %s\n",
				tracked[i].hid, acpi_format_exception(status));
			if (status != AE_NOT_FOUND)
				any_still_hidden = true;
			acpi_scan_lock_release();
			continue;
		}

		if (sta & ACPI_STA_DEVICE_PRESENT) {
			int ret = acpi_bus_scan(handle);

			pr_info(DRV_NAME ": rescanned %s (_STA=0x%llx, ret=%d)\n",
				tracked[i].hid, sta, ret);
			if (ret)
				any_still_hidden = true;
		} else {
			pr_debug(DRV_NAME ": %s still reports _STA=0x%llx, waiting\n",
				 tracked[i].hid, sta);
			any_still_hidden = true;
		}

		acpi_scan_lock_release();
	}

	if (!any_still_hidden) {
		atomic_set(&rescan_done, 1);
		return;
	}

	/*
	 * If samsung-galaxybook has not run CSFI/CSXI yet (for example on an
	 * older kernel without the driver), give it ~3s first, then fall back
	 * to evaluating H_EC.MBFD(1) once outside acpi_scan_lock.
	 */
	if (!mbfd_called && retries_left <= MAX_RETRIES - 3) {
		maybe_call_mbfd();
		retries_left--;
		queue_delayed_work(RESCAN_WQ, &rescan_work, msecs_to_jiffies(200));
		return;
	}

	if (retries_left > 0) {
		retries_left--;
		queue_delayed_work(RESCAN_WQ, &rescan_work, msecs_to_jiffies(1000));
	}
}

static void battery_rescan_notify(acpi_handle handle, u32 event, void *data)
{
	const char *hid = data;

	if (atomic_read(&rescan_done))
		return;

	if (event == ACPI_NOTIFY_DEVICE_CHECK || event == ACPI_NOTIFY_BUS_CHECK) {
		pr_info(DRV_NAME ": received ACPI notify 0x%x for %s, scheduling rescan\n",
			event, hid);
		mod_delayed_work(RESCAN_WQ, &rescan_work, 0);
	}
}

static const char *match_power_hid(const struct acpi_device_info *info)
{
	u32 i;

	if ((info->valid & ACPI_VALID_HID) && info->hardware_id.string) {
		if (!strcmp(info->hardware_id.string, "ACPI0003"))
			return "ACPI0003";
		if (!strcmp(info->hardware_id.string, "PNP0C0A"))
			return "PNP0C0A";
	}

	if (info->valid & ACPI_VALID_CID) {
		for (i = 0; i < info->compatible_id_list.count; i++) {
			const char *cid = info->compatible_id_list.ids[i].string;

			if (!cid)
				continue;
			if (!strcmp(cid, "ACPI0003"))
				return "ACPI0003";
			if (!strcmp(cid, "PNP0C0A"))
				return "PNP0C0A";
		}
	}

	return NULL;
}

static acpi_status collect_device_cb(acpi_handle handle, u32 lvl,
				     void *context, void **rv)
{
	struct acpi_device_info *info = NULL;
	const char *hid;

	if (num_tracked >= MAX_HANDLES)
		return AE_CTRL_TERMINATE;

	if (ACPI_FAILURE(acpi_get_object_info(handle, &info)) || !info)
		return AE_OK;

	hid = match_power_hid(info);
	kfree(info);

	if (hid) {
		tracked[num_tracked].handle = handle;
		tracked[num_tracked].hid = hid;
		tracked[num_tracked].notify_installed = false;
		num_tracked++;
	}
	return AE_OK;
}

static int __init battery_rescan_init(void)
{
	bool need_rescan = false;
	int i;

	INIT_DELAYED_WORK(&rescan_work, rescan_work_fn);

	if (!dmi_check_system(galaxybook_dmi_table) || !is_galaxybook_platform()) {
		pr_debug(DRV_NAME ": not a Samsung Galaxy Book platform, skipping\n");
		return 0;
	}

	/*
	 * Walk the ACPI namespace directly instead of calling acpi_get_devices():
	 * ACPICA's acpi_get_devices() evaluates _STA and skips devices where
	 * _STA == 0, which is the exact state of ADP1 and BAT1 when
	 * systemd-modules-load loads this module before samsung-galaxybook probes.
	 */
	acpi_walk_namespace(ACPI_TYPE_DEVICE, ACPI_ROOT_OBJECT,
			    ACPI_UINT32_MAX, collect_device_cb, NULL, NULL,
			    NULL);

	if (num_tracked == 0) {
		pr_warn(DRV_NAME ": no ACPI0003/PNP0C0A devices found in ACPI namespace\n");
		return 0;
	}

	for (i = 0; i < num_tracked; i++) {
		struct acpi_device *adev;
		bool enumerated;

		acpi_scan_lock_acquire();
		adev = acpi_get_acpi_dev(tracked[i].handle);
		enumerated = acpi_device_enumerated(adev);
		acpi_dev_put(adev);
		acpi_scan_lock_release();

		if (!enumerated) {
			acpi_status st;

			need_rescan = true;
			pr_info(DRV_NAME ": %s was not enumerated at boot, hooking rescan\n",
				tracked[i].hid);

			st = acpi_install_notify_handler(tracked[i].handle,
							 ACPI_SYSTEM_NOTIFY,
							 battery_rescan_notify,
							 (void *)tracked[i].hid);
			if (ACPI_SUCCESS(st))
				tracked[i].notify_installed = true;
			else
				pr_warn(DRV_NAME ": failed to install notify handler on %s: %s\n",
					tracked[i].hid, acpi_format_exception(st));
		}
	}

	if (need_rescan)
		queue_delayed_work(RESCAN_WQ, &rescan_work, msecs_to_jiffies(200));

	return 0;
}

static void __exit battery_rescan_exit(void)
{
	int i;

	atomic_set(&rescan_done, 1);
	for (i = 0; i < num_tracked; i++) {
		if (tracked[i].notify_installed)
			acpi_remove_notify_handler(tracked[i].handle,
						   ACPI_SYSTEM_NOTIFY,
						   battery_rescan_notify);
	}
	acpi_os_wait_events_complete();
	cancel_delayed_work_sync(&rescan_work);
}

module_init(battery_rescan_init);
module_exit(battery_rescan_exit);

MODULE_AUTHOR("Samsung Galaxy Book Linux Contributors");
MODULE_DESCRIPTION("Rescan hidden ACPI battery/AC devices on Samsung Galaxy Book laptops");
MODULE_LICENSE("GPL");
