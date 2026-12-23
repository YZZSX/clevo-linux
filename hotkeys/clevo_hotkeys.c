// SPDX-License-Identifier: GPL-2.0
/*
 * clevo_hotkeys - 把 Clevo / Insyde 固件的 Fn 组合键桥接到 Linux input 层
 *
 * ── 为什么需要这个东西（全部是 DSDT 取证结论，见 docs/verify-dsdt.md §8）──
 *
 * 这台机器的厂商热键不产生键盘扫描码。EC 触发 ACPI 查询 _Qxx，_Qxx 调 NEVT()：
 *
 *     If (DCHU.HKDR) { DCHU.EVNT = code; Notify (DCHU, code) }
 *     ElseIf (WMI.HKDR) { WMI.EVNT = code; Notify (WMI, 0xD0) }
 *
 * 两个 HKDR 都是「驱动就绪」握手位，_INI 里清 0，必须由驱动发 GCMD(0x46) 置 1，
 * 否则 NEVT 什么都不做。这就是"Linux 下按 Fn 键毫无反应"的根因。
 *
 * ── 为什么走 DCHU 而不是 WMI ──
 * PNP0C14(WMI) 那个 ACPI 设备被内核的 acpi-wmi 总线占着，装不了第二个通知处理器；
 * 而 DCHU(_HID CLV0001) 的 _STA 在 OSYS < 0x7DC 时返回 0，Linux 下 OSYS=0x03E8，
 * 所以它**不会被枚举成设备**，也就没人抢 —— 但它的命名空间对象、GCMD 方法、
 * EVNT 变量全都在，可以直接按路径拿到句柄、挂通知处理器。
 * 副作用（好事）：tuxedo-drivers 的 clevo_wmi / tuxedo_io 可以照常加载做风扇，
 * 因为它们等的是 WMI 分支，而 NEVT 现在优先走 DCHU 分支。
 *
 * ── 用法 ──
 *   modprobe clevo_hotkeys                          # 默认只打印事件码
 *   dmesg -w                                        # 按 Fn 键，看 "事件 0xNN"
 *   modprobe clevo_hotkeys keymap="0x5d:KEY_F21,0x59:KEY_PROG1"
 *
 * 事件码对应哪颗键没有公开文档（Clevo 也没写），所以必须现场标定一次。
 * 上游 tuxedo-drivers 的 clevo_keymap 里验证过的几个可以作为起点，见 README。
 */

#define pr_fmt(fmt) KBUILD_MODNAME ": " fmt

#include <linux/acpi.h>
#include <linux/init.h>
#include <linux/input.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/string.h>

#define DRIVER_NAME	"clevo_hotkeys"

#define GCMD_GET_EVENT	0x01	/* 读当前事件码（HKDR 为 1 时有效） */
#define GCMD_HKDR_READY	0x46	/* 置 HKDR=1 */

#define MAX_MAP		64

static acpi_handle dchu_handle;
static struct input_dev *hkdev;
static bool handler_installed;

static char *keymap = "";
module_param(keymap, charp, 0444);
MODULE_PARM_DESC(keymap,
	"事件码到按键的映射，逗号分隔，如 \"0x5d:KEY_F21,0x59:KEY_PROG1\"；码可十进制或 0x 前缀");

static bool verbose = true;
module_param(verbose, bool, 0644);
MODULE_PARM_DESC(verbose, "打印收到的每个事件码（标定用，默认开）");

static bool report_unknown;
module_param(report_unknown, bool, 0644);
MODULE_PARM_DESC(report_unknown, "未在 keymap 里的码是否上报 KEY_UNKNOWN（evtest 可见）");

struct hk_entry {
	u32 code;
	unsigned int key;
};

static struct hk_entry hk_map[MAX_MAP] __read_mostly;
static int hk_map_len __read_mostly;

/* 常用的几个名字；其余直接写数字（KEY_F13 = 183） */
static const struct {
	const char *name;
	unsigned int code;
} name_table[] = {
	{ "KEY_F13", KEY_F13 }, { "KEY_F14", KEY_F14 },
	{ "KEY_F15", KEY_F15 }, { "KEY_F16", KEY_F16 },
	{ "KEY_F17", KEY_F17 }, { "KEY_F18", KEY_F18 },
	{ "KEY_F19", KEY_F19 }, { "KEY_F20", KEY_F20 },
	{ "KEY_F21", KEY_F21 }, { "KEY_F22", KEY_F22 },
	{ "KEY_F23", KEY_F23 }, { "KEY_F24", KEY_F24 },
	{ "KEY_PROG1", KEY_PROG1 }, { "KEY_PROG2", KEY_PROG2 },
	{ "KEY_PROG3", KEY_PROG3 }, { "KEY_PROG4", KEY_PROG4 },
	{ "KEY_VOLUMEUP", KEY_VOLUMEUP }, { "KEY_VOLUMEDOWN", KEY_VOLUMEDOWN },
	{ "KEY_MUTE", KEY_MUTE }, { "KEY_MICMUTE", KEY_MICMUTE },
	{ "KEY_BRIGHTNESSUP", KEY_BRIGHTNESSUP },
	{ "KEY_BRIGHTNESSDOWN", KEY_BRIGHTNESSDOWN },
	{ "KEY_SWITCHVIDEOMODE", KEY_SWITCHVIDEOMODE },
	{ "KEY_CAMERA", KEY_CAMERA }, { "KEY_WLAN", KEY_WLAN },
	{ "KEY_BLUETOOTH", KEY_BLUETOOTH }, { "KEY_RFKILL", KEY_RFKILL },
	{ "KEY_TOUCHPAD_TOGGLE", KEY_TOUCHPAD_TOGGLE },
	{ "KEY_TOUCHPAD_ON", KEY_TOUCHPAD_ON },
	{ "KEY_TOUCHPAD_OFF", KEY_TOUCHPAD_OFF },
	{ "KEY_LIGHTS_TOGGLE", KEY_LIGHTS_TOGGLE },
	{ "KEY_KBDILLUMUP", KEY_KBDILLUMUP },
	{ "KEY_KBDILLUMDOWN", KEY_KBDILLUMDOWN },
	{ "KEY_KBDILLUMTOGGLE", KEY_KBDILLUMTOGGLE },
	{ "KEY_SLEEP", KEY_SLEEP }, { "KEY_SUSPEND", KEY_SUSPEND },
	{ "KEY_DISPLAY_OFF", KEY_DISPLAY_OFF }, { "KEY_POWER", KEY_POWER },
	{ "KEY_UNKNOWN", KEY_UNKNOWN },
};

static unsigned int name_to_key(const char *s, int *ok)
{
	int i;

	*ok = 1;
	for (i = 0; i < ARRAY_SIZE(name_table); i++)
		if (!strcmp(s, name_table[i].name))
			return name_table[i].code;
	*ok = 0;
	return 0;
}

static int parse_keymap(const char *s)
{
	char *buf, *tok, *colon, *val;
	unsigned int code, key;
	int ok, ret = 0;

	if (!s || !*s)
		return 0;

	buf = kstrdup(s, GFP_KERNEL);
	if (!buf)
		return -ENOMEM;

	for (tok = strsep(&buf, ","); tok; tok = strsep(&buf, ",")) {
		tok = strstrip(tok);
		if (!*tok)
			continue;

		colon = strchr(tok, ':');
		if (!colon) {
			pr_err("keymap: 缺少 ':' -> \"%s\"\n", tok);
			ret = -EINVAL;
			goto out;
		}
		*colon = '\0';
		val = strstrip(colon + 1);

		if (kstrtouint(strstrip(tok), 0, &code)) {
			pr_err("keymap: 事件码不是数字 -> \"%s\"\n", tok);
			ret = -EINVAL;
			goto out;
		}
		if (kstrtouint(val, 0, &key)) {
			key = name_to_key(val, &ok);
			if (!ok) {
				pr_err("keymap: 不认识的键名 -> \"%s\"（也可直接写数字）\n", val);
				ret = -EINVAL;
				goto out;
			}
		}
		if (hk_map_len >= MAX_MAP) {
			pr_err("keymap: 最多 %d 条\n", MAX_MAP);
			ret = -EINVAL;
			goto out;
		}
		hk_map[hk_map_len].code = code;
		hk_map[hk_map_len].key = key;
		hk_map_len++;
		pr_info("映射 0x%02x -> keycode %u\n", code, key);
	}
out:
	kfree(buf);
	return ret;
}

/*
 * 调 DCHU.GCMD(0, cmd, Package{Buffer(4)})。
 * DSDT 里 DCHU.GCMD 的第一句是 ARGP = DerefOf (Arg2[0])，所以 Arg2 必须是
 * 「包着一个 buffer 的 package」，直接给整数会被 DerefOf 报错。
 */
static int dchu_gcmd(u32 cmd, u32 *out)
{
	u8 zeros[4] = { 0 };
	union acpi_object buf_obj;
	union acpi_object pkg_obj;
	union acpi_object args[3];
	struct acpi_object_list arg_list;
	struct acpi_buffer res = { ACPI_ALLOCATE_BUFFER, NULL };
	acpi_status st;

	memset(&buf_obj, 0, sizeof(buf_obj));
	buf_obj.type = ACPI_TYPE_BUFFER;
	buf_obj.buffer.length = sizeof(zeros);
	buf_obj.buffer.pointer = zeros;

	memset(&pkg_obj, 0, sizeof(pkg_obj));
	pkg_obj.type = ACPI_TYPE_PACKAGE;
	pkg_obj.package.count = 1;
	pkg_obj.package.elements = &buf_obj;

	memset(args, 0, sizeof(args));
	args[0].type = ACPI_TYPE_INTEGER;
	args[0].integer.value = 0;
	args[1].type = ACPI_TYPE_INTEGER;
	args[1].integer.value = cmd;
	args[2] = pkg_obj;

	arg_list.count = ARRAY_SIZE(args);
	arg_list.pointer = args;

	st = acpi_evaluate_object(dchu_handle, "GCMD", &arg_list, &res);
	if (ACPI_FAILURE(st)) {
		pr_err("GCMD(0x%02x) 失败: %s\n", cmd, acpi_format_exception(st));
		return -EIO;
	}

	if (out) {
		if (res.length >= sizeof(union acpi_object) &&
		    ((union acpi_object *)res.pointer)->type == ACPI_TYPE_INTEGER)
			*out = (u32)((union acpi_object *)res.pointer)->integer.value;
		else
			*out = 0xFFFFFFFF;
	}
	kfree(res.pointer);
	return 0;
}

static void clevo_hotkeys_report(u32 code)
{
	unsigned int key = 0;
	int i, mapped = 0;

	for (i = 0; i < hk_map_len; i++) {
		if (hk_map[i].code == code) {
			key = hk_map[i].key;
			mapped = 1;
			break;
		}
	}

	if (verbose)
		pr_info("事件 0x%02x%s\n", code,
			mapped ? "" : "（keymap 里还没有，记下来）");

	if (!hkdev || (!mapped && !report_unknown))
		return;

	input_report_key(hkdev, mapped ? key : KEY_UNKNOWN, 1);
	input_sync(hkdev);
	input_report_key(hkdev, mapped ? key : KEY_UNKNOWN, 0);
	input_sync(hkdev);
}

static void clevo_hotkeys_notify(acpi_handle handle, u32 event, void *data)
{
	u32 code = 0;

	if (!dchu_gcmd(GCMD_GET_EVENT, &code) && code != 0 && code != 0xFFFFFFFF)
		clevo_hotkeys_report(code);
}

static int __init clevo_hotkeys_init(void)
{
	static const char *const paths[] = {
		"\\_SB.DCHU", "\\_SB.PC00.LPCB.DCHU", "\\_SB.PCI0.LPCB.DCHU",
	};
	acpi_status st;
	u32 dummy = 0;
	int i, ret;

	ret = parse_keymap(keymap);
	if (ret)
		return ret;

	for (i = 0; i < ARRAY_SIZE(paths); i++) {
		st = acpi_get_handle(NULL, (acpi_string)paths[i], &dchu_handle);
		if (ACPI_SUCCESS(st) && dchu_handle) {
			pr_info("找到 %s\n", paths[i]);
			break;
		}
		dchu_handle = NULL;
	}
	if (!dchu_handle) {
		pr_err("命名空间里没有 DCHU，这台机器可能不是这套固件\n");
		return -ENODEV;
	}

	/* 握手：不置 HKDR，NEVT 一进去就什么都不做 */
	if (dchu_gcmd(GCMD_HKDR_READY, &dummy)) {
		pr_err("GCMD(0x46) 握手失败，热键不会到达\n");
		return -EIO;
	}
	pr_info("HKDR 已置位\n");

	/* 先挂处理器再建设备，避免漏掉第一个事件 */
	st = acpi_install_notify_handler(dchu_handle, ACPI_DEVICE_NOTIFY,
					 clevo_hotkeys_notify, NULL);
	if (ACPI_FAILURE(st)) {
		pr_err("通知处理器挂不上: %s（clevo_acpi 之类已经占了？）\n",
		       acpi_format_exception(st));
		return -EBUSY;
	}
	handler_installed = true;

	hkdev = input_allocate_device();
	if (!hkdev) {
		ret = -ENOMEM;
		goto err_handler;
	}

	hkdev->name = "Clevo Hotkeys";
	hkdev->phys = "clevo/input0";
	hkdev->id.bustype = BUS_HOST;
	hkdev->id.vendor = 0x1558;	/* Clevo */
	hkdev->id.product = 0x0001;
	set_bit(EV_KEY, hkdev->evbit);
	set_bit(EV_SYN, hkdev->evbit);
	set_bit(KEY_UNKNOWN, hkdev->keybit);
	for (i = 0; i < hk_map_len; i++)
		set_bit(hk_map[i].key, hkdev->keybit);

	ret = input_register_device(hkdev);
	if (ret) {
		input_free_device(hkdev);
		hkdev = NULL;
		goto err_handler;
	}

	pr_info("就绪：keymap %d 条，verbose=%d\n", hk_map_len, verbose);
	return 0;

err_handler:
	acpi_remove_notify_handler(dchu_handle, ACPI_DEVICE_NOTIFY,
				   clevo_hotkeys_notify);
	handler_installed = false;
	return ret;
}

static void __exit clevo_hotkeys_exit(void)
{
	if (handler_installed)
		acpi_remove_notify_handler(dchu_handle, ACPI_DEVICE_NOTIFY,
					   clevo_hotkeys_notify);
	if (hkdev)
		input_unregister_device(hkdev);
}

module_init(clevo_hotkeys_init);
module_exit(clevo_hotkeys_exit);

MODULE_AUTHOR("aohg");
MODULE_DESCRIPTION("Clevo/Insyde Fn 热键 -> Linux input 桥（DCHU/GCMD 通道）");
MODULE_LICENSE("GPL");
