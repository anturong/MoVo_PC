# -*- coding: utf-8 -*-
"""Windows 侧蓝牙 HID 探针（纯 ctypes，无需 pip 依赖）。

用途：手机上的「蓝牙遥控器」配对到电脑后，
  1) 向 HID 类驱动索取原始 HID Report Descriptor 并解析成可读表格；
  2) 用 Raw Input 记录实际发过来的每一个 input report 的原始字节。

用法：
  python bt_hid_probe.py scan            # 扫描当前所有 HID 设备的描述符
  python bt_hid_probe.py watch           # 记录基线 -> 等新设备插入/配对 -> 打印字节
  python bt_hid_probe.py watch --out X.log

watch 模式启动后，在手机上打开蓝牙遥控器并连接这台电脑，按方向键 / 确认 / 返回 / 音量键，
终端与日志文件里就会留下完整报文。Ctrl+C 结束。
"""
import ctypes
import datetime
import os
import sys
import time
from ctypes import wintypes

# ---------------------------------------------------------------- 常量
HID_GUID_DATA = (ctypes.c_ubyte * 8)(0x88, 0xCB, 0x00, 0x11, 0x11, 0x00, 0x00, 0x30)


class GUID(ctypes.Structure):
    _fields_ = [("Data1", wintypes.DWORD), ("Data2", wintypes.WORD),
                ("Data3", wintypes.WORD), ("Data4", ctypes.c_ubyte * 8)]


GUID_DEVINTERFACE_HID = GUID(0x4D1E55B2, 0xF16F, 0x11CF, HID_GUID_DATA)

CR_SUCCESS = 0
CM_GET_DEVICE_INTERFACE_LIST_PRESENT = 0
GENERIC_READ = 0x80000000
FILE_SHARE_READ = 1
FILE_SHARE_WRITE = 2
OPEN_EXISTING = 3
INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value
IOCTL_HID_GET_REPORT_DESCRIPTOR = 0x000B0004

WM_INPUT = 0x00FF
WM_QUIT = 0x0012
PM_REMOVE = 1
HWND_MESSAGE = 0xFFFFFFFFFFFFFFFD
RIDEV_INPUTSINK = 0x00000100
RIDEV_PAGEONLY = 0x00000020
RIDEV_DEVNOTIFY = 0x00002000
RID_INPUT = 0x10000003
RIDI_DEVICENAME = 0x20000007
RIM_TYPEMOUSE, RIM_TYPEKEYBOARD, RIM_TYPEHID = 0, 1, 2


class HIDD_ATTRIBUTES(ctypes.Structure):
    _fields_ = [("Size", wintypes.ULONG), ("VendorID", wintypes.USHORT),
                ("ProductID", wintypes.USHORT), ("VersionNumber", wintypes.USHORT)]


class HIDP_CAPS(ctypes.Structure):
    _fields_ = [("Usage", wintypes.USHORT), ("UsagePage", wintypes.USHORT),
                ("InputReportByteLength", wintypes.USHORT),
                ("OutputReportByteLength", wintypes.USHORT),
                ("FeatureReportByteLength", wintypes.USHORT),
                ("Reserved", wintypes.USHORT * 17),
                ("NumberLinkCollectionNodes", wintypes.USHORT),
                ("NumberInputButtonCaps", wintypes.USHORT),
                ("NumberInputValueCaps", wintypes.USHORT),
                ("NumberInputDataIndices", wintypes.USHORT),
                ("NumberOutputButtonCaps", wintypes.USHORT),
                ("NumberOutputValueCaps", wintypes.USHORT),
                ("NumberOutputDataIndices", wintypes.USHORT),
                ("NumberFeatureButtonCaps", wintypes.USHORT),
                ("NumberFeatureValueCaps", wintypes.USHORT),
                ("NumberFeatureDataIndices", wintypes.USHORT)]


HIDP_STATUS_SUCCESS = 0x00110000
HIDP_INPUT = 0


class HIDP_BUTTON_CAPS(ctypes.Structure):
    _fields_ = [("UsagePage", wintypes.USHORT), ("ReportID", ctypes.c_ubyte),
                ("IsAlias", ctypes.c_ubyte), ("BitField", wintypes.USHORT),
                ("LinkCollection", wintypes.USHORT), ("LinkUsage", wintypes.USHORT),
                ("LinkUsagePage", wintypes.USHORT), ("IsRange", ctypes.c_ubyte),
                ("IsStringRange", ctypes.c_ubyte), ("IsDesignatorRange", ctypes.c_ubyte),
                ("IsAbsolute", ctypes.c_ubyte),
                ("ReportCount", wintypes.USHORT), ("Reserved2", wintypes.USHORT),
                ("Reserved", wintypes.ULONG * 9),
                ("UsageMin", wintypes.USHORT), ("UsageMax", wintypes.USHORT),
                ("StringMin", wintypes.USHORT), ("StringMax", wintypes.USHORT),
                ("DesignatorMin", wintypes.USHORT), ("DesignatorMax", wintypes.USHORT),
                ("DataIndexMin", wintypes.USHORT), ("DataIndexMax", wintypes.USHORT)]


class HIDP_VALUE_CAPS(ctypes.Structure):
    _fields_ = [("UsagePage", wintypes.USHORT), ("ReportID", ctypes.c_ubyte),
                ("IsAlias", ctypes.c_ubyte), ("BitField", wintypes.USHORT),
                ("LinkCollection", wintypes.USHORT), ("LinkUsage", wintypes.USHORT),
                ("LinkUsagePage", wintypes.USHORT), ("IsRange", ctypes.c_ubyte),
                ("IsStringRange", ctypes.c_ubyte), ("IsDesignatorRange", ctypes.c_ubyte),
                ("IsAbsolute", ctypes.c_ubyte), ("HasNull", ctypes.c_ubyte),
                ("Reserved", ctypes.c_ubyte), ("BitSize", wintypes.USHORT),
                ("ReportCount", wintypes.USHORT), ("Reserved2", wintypes.USHORT * 5),
                ("UnitsExp", wintypes.ULONG), ("Units", wintypes.ULONG),
                ("LogicalMin", wintypes.LONG), ("LogicalMax", wintypes.LONG),
                ("PhysicalMin", wintypes.LONG), ("PhysicalMax", wintypes.LONG),
                ("UsageMin", wintypes.USHORT), ("UsageMax", wintypes.USHORT),
                ("StringMin", wintypes.USHORT), ("StringMax", wintypes.USHORT),
                ("DesignatorMin", wintypes.USHORT), ("DesignatorMax", wintypes.USHORT),
                ("DataIndexMin", wintypes.USHORT), ("DataIndexMax", wintypes.USHORT)]


class RAWINPUTDEVICE(ctypes.Structure):
    _fields_ = [("usUsagePage", wintypes.USHORT), ("usUsage", wintypes.USHORT),
                ("dwFlags", wintypes.DWORD), ("hwndTarget", wintypes.HWND)]


class RAWINPUTHEADER(ctypes.Structure):
    _fields_ = [("dwType", wintypes.DWORD), ("dwSize", wintypes.DWORD),
                ("hDevice", wintypes.HANDLE), ("wParam", wintypes.WPARAM)]


class RAWMOUSE(ctypes.Structure):
    _fields_ = [("usFlags", wintypes.USHORT), ("usButtonFlags", wintypes.USHORT),
                ("usButtonData", wintypes.USHORT), ("ulRawButtons", wintypes.ULONG),
                ("lLastX", wintypes.LONG), ("lLastY", wintypes.LONG),
                ("ulExtraInformation", wintypes.ULONG)]


class RAWKEYBOARD(ctypes.Structure):
    _fields_ = [("MakeCode", wintypes.USHORT), ("Flags", wintypes.USHORT),
                ("Reserved", wintypes.USHORT), ("VKey", wintypes.USHORT),
                ("Message", wintypes.UINT), ("ExtraInformation", wintypes.ULONG)]


class RAWHID(ctypes.Structure):
    _fields_ = [("dwSizeHid", wintypes.DWORD), ("dwCount", wintypes.DWORD),
                ("bRawData", ctypes.c_ubyte * 1)]


class _U(ctypes.Union):
    _fields_ = [("mouse", RAWMOUSE), ("keyboard", RAWKEYBOARD), ("hid", RAWHID)]


class RAWINPUT(ctypes.Structure):
    _fields_ = [("header", RAWINPUTHEADER), ("u", _U)]


# ---------------------------------------------------------------- Win32
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
u32 = ctypes.WinDLL("user32", use_last_error=True)
hid = ctypes.WinDLL("hid", use_last_error=True)
cfg = ctypes.WinDLL("cfgmgr32", use_last_error=True)

k32.CreateFileW.restype = wintypes.HANDLE
k32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                            ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD,
                            wintypes.HANDLE]
k32.CloseHandle.argtypes = [wintypes.HANDLE]
k32.DeviceIoControl.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.c_void_p,
                                wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD,
                                ctypes.POINTER(wintypes.DWORD), ctypes.c_void_p]
k32.GetModuleHandleW.restype = wintypes.HMODULE
k32.GetModuleHandleW.argtypes = [wintypes.LPCWSTR]

cfg.CM_Get_Device_Interface_ListW.argtypes = [ctypes.POINTER(GUID), wintypes.LPCWSTR,
                                               ctypes.c_void_p, wintypes.ULONG,
                                               wintypes.ULONG]
cfg.CM_Get_Device_Interface_ListW.restype = wintypes.DWORD

hid.HidD_GetAttributes.argtypes = [wintypes.HANDLE, ctypes.POINTER(HIDD_ATTRIBUTES)]
hid.HidD_GetProductString.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.ULONG]
hid.HidD_GetManufacturerString.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.ULONG]
hid.HidD_GetSerialNumberString.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.ULONG]
hid.HidD_GetPreparsedData.argtypes = [wintypes.HANDLE, ctypes.POINTER(ctypes.c_void_p)]
hid.HidD_FreePreparsedData.argtypes = [ctypes.c_void_p]
hid.HidP_GetCaps.argtypes = [ctypes.c_void_p, ctypes.POINTER(HIDP_CAPS)]
hid.HidP_GetButtonCaps.argtypes = [wintypes.ULONG, ctypes.c_void_p,
                                   ctypes.POINTER(wintypes.USHORT), ctypes.c_void_p]
hid.HidP_GetValueCaps.argtypes = [wintypes.ULONG, ctypes.c_void_p,
                                  ctypes.POINTER(wintypes.USHORT), ctypes.c_void_p]

u32.CreateWindowExW.restype = wintypes.HWND
u32.CreateWindowExW.argtypes = [wintypes.DWORD, wintypes.LPCWSTR, wintypes.LPCWSTR,
                                wintypes.DWORD, ctypes.c_int, ctypes.c_int,
                                ctypes.c_int, ctypes.c_int, wintypes.HWND,
                                wintypes.HMENU, wintypes.HINSTANCE, ctypes.c_void_p]
u32.RegisterRawInputDevices.argtypes = [ctypes.POINTER(RAWINPUTDEVICE),
                                        wintypes.UINT, wintypes.UINT]
u32.PeekMessageW.argtypes = [ctypes.POINTER(wintypes.MSG), wintypes.HWND,
                             wintypes.UINT, wintypes.UINT, wintypes.UINT]
u32.TranslateMessage.argtypes = [ctypes.POINTER(wintypes.MSG)]
u32.DispatchMessageW.argtypes = [ctypes.POINTER(wintypes.MSG)]
u32.GetRawInputData.argtypes = [wintypes.HANDLE, wintypes.UINT, ctypes.c_void_p,
                                ctypes.POINTER(wintypes.UINT), wintypes.UINT]
u32.GetRawInputData.restype = wintypes.UINT
u32.GetRawInputDeviceInfoW.argtypes = [wintypes.HANDLE, wintypes.UINT,
                                       ctypes.c_void_p, ctypes.POINTER(wintypes.UINT)]

# ---------------------------------------------------------------- 描述符
USAGE_NAMES = {
    0x01: {0x01: "Pointer", 0x02: "Mouse", 0x06: "Keyboard", 0x07: "Keypad",
           0x30: "X", 0x31: "Y", 0x38: "Wheel", 0x81: "System Power Down",
           0x82: "System Sleep", 0x83: "System Wake Up"},
    0x07: {0x28: "Enter", 0x29: "Escape", 0x2A: "Backspace", 0x2B: "Tab",
           0x4F: "Right", 0x50: "Left", 0x51: "Down", 0x52: "Up",
           0x00: "None", 0xE0: "LCtrl", 0xE1: "LShift", 0xE2: "LAlt",
           0xE3: "LGui", 0xE4: "RCtrl"},
    0x0C: {0x30: "Power", 0x40: "Menu", 0x41: "Menu Pick / OK", 0x42: "Menu Up",
           0x43: "Menu Down", 0x44: "Menu Left", 0x45: "Menu Right",
           0x81: "Assign Selection", 0x88: "Menu Exit", 0x89: "Menu Select",
           0xB0: "Play", 0xB1: "Pause", 0xB2: "Record", 0xB3: "Fast Fwd",
           0xB4: "Rewind", 0xB5: "Next Track", 0xB6: "Prev Track",
           0xB7: "Stop", 0xB8: "Eject", 0xCD: "Play / Pause", 0xE2: "Mute",
           0xE9: "Volume +", 0xEA: "Volume -", 0x221: "AC Search",
           0x223: "AC Home", 0x224: "AC Back", 0x225: "AC Forward",
           0x226: "AC Stop", 0x227: "AC Refresh", 0x22A: "AC Bookmarks"},
    0x0B: {0x01: "Telephone", 0x05: "Headset", 0x20: "Hook Switch"},
}

COLL_NAMES = {0x00: "Physical", 0x01: "Application", 0x02: "Logical",
              0x03: "Report", 0x04: "Named Array", 0x05: "Usage Switch",
              0x06: "Usage Modifier"}


def usage_name(page, usage):
    return USAGE_NAMES.get(page, {}).get(usage, "")


def parse_descriptor(data):
    g = dict(usage_page=0, logical_min=0, logical_max=0, physical_min=0,
             physical_max=0, report_size=0, report_count=0, report_id=0, unit=0)
    loc = dict(usages=[], umin=None, umax=None)
    lines = []
    i = 0
    while i < len(data):
        b = data[i]
        i += 1
        if b == 0:
            break
        if b == 0xFE:                     # long item
            if i + 2 > len(data):
                break
            n, tag = data[i], data[i + 1]
            i += 2 + n
            lines.append(("LONG", "tag=%02X size=%d" % (tag, n)))
            continue
        n = b & 0x03
        n = 4 if n == 3 else n
        typ, tag = (b >> 2) & 0x03, b >> 4
        raw = bytes(data[i:i + n])
        i += n
        if len(raw) < n:
            break
        u = int.from_bytes(raw, "little", signed=False)
        s = int.from_bytes(raw, "little", signed=True)

        if typ == 1:                     # Global
            keys = {0: "usage_page", 1: "logical_min", 2: "logical_max",
                    3: "physical_min", 4: "physical_max", 6: "unit",
                    7: "report_size", 8: "report_id", 9: "report_count"}
            if tag in keys:
                g[keys[tag]] = s if tag in (1, 2, 3, 4) else u
            elif tag == 10:
                lines.append(("PUSH", ""))
            elif tag == 11:
                lines.append(("POP", ""))
        elif typ == 2:                   # Local
            if tag == 0:
                loc["usages"].append(u)
            elif tag == 1:
                loc["umin"] = u
            elif tag == 2:
                loc["umax"] = u
        elif typ == 0:                   # Main
            if tag == 10:
                lines.append(("COLLECTION",
                              "%s (0x%02X) page=0x%02X usage=0x%02X %s" %
                              (COLL_NAMES.get(u & 0xFF, "?"), u & 0xFF,
                               g["usage_page"], loc["usages"][0] if loc["usages"] else 0,
                               usage_name(g["usage_page"], loc["usages"][0] if loc["usages"] else 0))))
            elif tag == 12:
                lines.append(("END COLLECTION", ""))
            elif tag in (8, 9, 11):
                kind = {8: "INPUT", 9: "OUTPUT", 11: "FEATURE"}[tag]
                flags = []
                flags.append("Const" if u & 1 else "Data")
                flags.append("Var" if u & 2 else "Array")
                flags.append("Rel" if u & 4 else "Abs")
                if u & 8:
                    flags.append("NoWrap")
                if u & 0x10:
                    flags.append("NonLinear")
                if u & 0x40:
                    flags.append("NullState")
                if u & 0x80:
                    flags.append("BufferedBytes")
                usages = loc["usages"]
                if loc["umin"] is not None and loc["umax"] is not None:
                    usages = list(range(loc["umin"], loc["umax"] + 1))
                us = ""
                if usages and len(usages) <= 12:
                    us = ", ".join("0x%02X%s" % (x, (" " + usage_name(g["usage_page"], x))
                                                  if usage_name(g["usage_page"], x) else "")
                                   for x in usages)
                elif usages:
                    us = "0x%02X..0x%02X (%d 个)" % (usages[0], usages[-1], len(usages))
                lines.append((kind, "ID=%d size=%d count=%d bits=%d page=0x%02X "
                              "logical=%d..%d %s usages=[%s]" %
                              (g["report_id"], g["report_size"], g["report_count"],
                               g["report_size"] * g["report_count"], g["usage_page"],
                               g["logical_min"], g["logical_max"], ",".join(flags), us)))
            loc = dict(usages=[], umin=None, umax=None)
    return lines


def hid_string(fn, h):
    buf = (wintypes.WCHAR * 256)()
    ok = fn(h, ctypes.cast(buf, ctypes.c_void_p), 512)
    return buf.value if ok else ""


def enum_paths():
    buf = (wintypes.WCHAR * 32768)()
    ret = cfg.CM_Get_Device_Interface_ListW(
        ctypes.byref(GUID_DEVINTERFACE_HID), None,
        ctypes.cast(buf, ctypes.c_void_p), 32768,
        CM_GET_DEVICE_INTERFACE_LIST_PRESENT)
    if ret != CR_SUCCESS:
        return []
    out, cur = [], []
    for ch in buf:
        if ch == "\x00":
            if cur:
                out.append("".join(cur))
                cur = []
            else:
                break
        else:
            cur.append(ch)
    return out


def probe_path(path):
    h = k32.CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                        None, OPEN_EXISTING, 0, None)
    if not h or h == INVALID_HANDLE_VALUE:
        return None
    info = dict(path=path)
    try:
        a = HIDD_ATTRIBUTES(Size=ctypes.sizeof(HIDD_ATTRIBUTES))
        if hid.HidD_GetAttributes(h, ctypes.byref(a)):
            info["vid"], info["pid"], info["ver"] = a.VendorID, a.ProductID, a.VersionNumber
        info["product"] = hid_string(hid.HidD_GetProductString, h)
        info["vendor"] = hid_string(hid.HidD_GetManufacturerString, h)
        info["serial"] = hid_string(hid.HidD_GetSerialNumberString, h)
        pp = ctypes.c_void_p()
        if hid.HidD_GetPreparsedData(h, ctypes.byref(pp)):
            caps = HIDP_CAPS()
            if hid.HidP_GetCaps(pp, ctypes.byref(caps)) in (0, HIDP_STATUS_SUCCESS):
                info["caps"] = dict(usage=caps.Usage, page=caps.UsagePage,
                                    in_len=caps.InputReportByteLength,
                                    out_len=caps.OutputReportByteLength,
                                    feat_len=caps.FeatureReportByteLength)
                info["layout"] = parsed_layout(pp, caps)
            hid.HidD_FreePreparsedData(pp)
    finally:
        k32.CloseHandle(h)
    return info


def parsed_layout(pp, caps):
    """从 preparsed data 还原 report descriptor 的逻辑布局。"""
    out = []
    nb = wintypes.USHORT(caps.NumberInputButtonCaps)
    bcaps = (HIDP_BUTTON_CAPS * max(1, nb.value))()
    if hid.HidP_GetButtonCaps(HIDP_INPUT, bcaps, ctypes.byref(nb), pp) in (0, HIDP_STATUS_SUCCESS):
        for i in range(min(nb.value, caps.NumberInputButtonCaps)):
            b = bcaps[i]
            if b.IsRange:
                lo, hi = b.UsageMin, b.UsageMax
                us = "0x%02X..0x%02X (%d 键)" % (lo, hi, hi - lo + 1)
                if hi - lo <= 12:
                    us += " " + ", ".join("0x%02X %s" % (x, usage_name(b.UsagePage, x))
                                          for x in range(lo, hi + 1)
                                          if usage_name(b.UsagePage, x))
            else:
                us = "0x%02X %s" % (b.UsageMin, usage_name(b.UsagePage, b.UsageMin))
            out.append("BUTTON  ID=%-3d page=0x%02X bit=%-3d %s  %s" %
                       (b.ReportID, b.UsagePage, b.BitField, us,
                        "Absolute" if b.IsAbsolute else "Var"))
    nv = wintypes.USHORT(caps.NumberInputValueCaps)
    vcaps = (HIDP_VALUE_CAPS * max(1, nv.value))()
    if hid.HidP_GetValueCaps(HIDP_INPUT, vcaps, ctypes.byref(nv), pp) in (0, HIDP_STATUS_SUCCESS):
        for i in range(min(nv.value, caps.NumberInputValueCaps)):
            v = vcaps[i]
            if v.IsRange:
                us = "0x%02X..0x%02X" % (v.UsageMin, v.UsageMax)
            else:
                us = "0x%02X %s" % (v.UsageMin, usage_name(v.UsagePage, v.UsageMin))
            out.append("VALUE   ID=%-3d page=0x%02X bit=%-3d size=%-2d count=%-2d "
                       "logical=%d..%d usages=[%s] %s" %
                       (v.ReportID, v.UsagePage, v.BitField, v.BitSize, v.ReportCount,
                        v.LogicalMin, v.LogicalMax, us,
                        "Absolute" if v.IsAbsolute else "Relative"))
    return out


def show(info, write=print):
    c = info.get("caps", {})
    write("  VID/PID    : %04X:%04X  ver=%04X" %
          (info.get("vid", 0), info.get("pid", 0), info.get("ver", 0)))
    write("  产品       : %s / %s / S/N %s" %
          (info.get("product", ""), info.get("vendor", ""), info.get("serial", "")))
    if c:
        write("  顶级集合   : page=0x%02X usage=0x%02X  INPUT %d B / OUTPUT %d B / FEATURE %d B" %
              (c["page"], c["usage"], c["in_len"], c["out_len"], c["feat_len"]))
    layout = info.get("layout")
    if layout:
        write("  report descriptor 解析布局（Windows preparsed data）:")
        for line in layout:
            write("    " + line)
    else:
        write("  report descriptor: 无法解析 (err=%d)" % ctypes.get_last_error())


def log_line(f, text):
    ts = datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3]
    line = "[%s] %s" % (ts, text)
    print(line, flush=True)
    if f:
        f.write(line + "\n")
        f.flush()


def device_name(hdev):
    n = wintypes.UINT(0)
    u32.GetRawInputDeviceInfoW(hdev, RIDI_DEVICENAME, None, ctypes.byref(n))
    if not n.value:
        return "?"
    buf = (wintypes.WCHAR * (n.value + 2))()
    u32.GetRawInputDeviceInfoW(hdev, RIDI_DEVICENAME,
                               ctypes.cast(buf, ctypes.c_void_p), ctypes.byref(n))
    return buf.value


def handle_raw_input(lparam, f):
    hraw = ctypes.c_void_p(lparam if lparam >= 0 else lparam & 0xFFFFFFFFFFFFFFFF)
    size = wintypes.UINT(0)
    u32.GetRawInputData(hraw, RID_INPUT, None, ctypes.byref(size),
                        ctypes.sizeof(RAWINPUTHEADER))
    if not size.value:
        return
    buf = (ctypes.c_ubyte * (size.value + 32))()
    got = u32.GetRawInputData(hraw, RID_INPUT, ctypes.cast(buf, ctypes.c_void_p),
                              ctypes.byref(size), ctypes.sizeof(RAWINPUTHEADER))
    if got == 0xFFFFFFFF:
        return
    ri = ctypes.cast(buf, ctypes.POINTER(RAWINPUT)).contents
    name = device_name(ri.header.hDevice)
    typ = ri.header.dwType
    if typ == RIM_TYPEHID:
        n = ri.u.hid.dwSizeHid * ri.u.hid.dwCount
        arr = ctypes.cast(ctypes.byref(ri.u.hid.bRawData),
                          ctypes.POINTER(ctypes.c_ubyte * max(1, n))).contents
        data = bytes(arr[:n])
        log_line(f, "HID  bytes=%-3d %-24s %s" %
                 (len(data), " ".join("%02X" % x for x in data[:16]), name))
    elif typ == RIM_TYPEKEYBOARD:
        k = ri.u.keyboard
        log_line(f, "KEY  make=0x%02X vkey=0x%02X flags=0x%02X msg=0x%04X  %s" %
                 (k.MakeCode, k.VKey, k.Flags, k.Message, name))
    elif typ == RIM_TYPEMOUSE:
        m = ri.u.mouse
        if m.usButtonFlags == 0:      # 丢弃本机鼠标的相对位移噪声
            return
        log_line(f, "MOUSE btn=0x%04X dx=%d dy=%d  %s" %
                 (m.usButtonFlags, m.lLastX, m.lLastY, name))


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "scan"
    out_path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "bt_hid_capture.log")
    if "--out" in sys.argv:
        out_path = sys.argv[sys.argv.index("--out") + 1]

    if mode == "scan":
        paths = enum_paths()
        print("当前 HID 设备接口 %d 个\n" % len(paths))
        for p in paths:
            print("-" * 78)
            print(p)
            info = probe_path(p)
            show(info) if info else print("  (打不开)", ctypes.get_last_error())
        return

    if mode != "watch":
        print(__doc__)
        return

    known = set(enum_paths())
    print("基线：%d 个 HID 接口。等待新的蓝牙 HID 设备…" % len(known))
    print("请在手机上打开「蓝牙遥控器」，连接/配对到这台电脑，然后按方向键、确认、返回、音量键。\n")

    hinst = k32.GetModuleHandleW(None)
    hwnd = u32.CreateWindowExW(0, "STATIC", "movo_hid_probe", 0, 0, 0, 0, 0,
                               ctypes.c_void_p(HWND_MESSAGE), None, hinst, None)
    if not hwnd:
        print("创建消息窗口失败 err=%d" % ctypes.get_last_error())
        return
    pages = (0x01, 0x07, 0x0C, 0x0B, 0x0D, 0x0E, 0xFF)
    devs = (RAWINPUTDEVICE * len(pages))(
        *[RAWINPUTDEVICE(pg, 0, RIDEV_INPUTSINK | RIDEV_PAGEONLY | RIDEV_DEVNOTIFY,
                         hwnd) for pg in pages])
    ok = u32.RegisterRawInputDevices(devs, len(pages), ctypes.sizeof(RAWINPUTDEVICE))
    print("Raw Input 注册: %s (err=%d)" % ("OK" if ok else "FAILED", ctypes.get_last_error()))

    f = open(out_path, "a", encoding="utf-8")
    log_line(f, "=== watch 启动，基线 %d 个设备，日志 %s ===" % (len(known), out_path))
    msg = wintypes.MSG()
    last_poll = 0.0
    try:
        while True:
            while u32.PeekMessageW(ctypes.byref(msg), None, 0, 0, PM_REMOVE):
                if msg.message == WM_QUIT:
                    raise KeyboardInterrupt
                if msg.message == WM_INPUT:
                    handle_raw_input(msg.lParam, f)
                u32.TranslateMessage(ctypes.byref(msg))
                u32.DispatchMessageW(ctypes.byref(msg))
            now = time.time()
            if now - last_poll > 1.0:
                last_poll = now
                for p in enum_paths():
                    if p in known:
                        continue
                    known.add(p)
                    info = probe_path(p)
                    log_line(f, "=== 新设备接入 ===")
                    log_line(f, p)
                    show(info, lambda s: log_line(f, "  " + s)) if info else None
            time.sleep(0.03)
    except KeyboardInterrupt:
        log_line(f, "=== watch 结束 ===")
    finally:
        f.close()


if __name__ == "__main__":
    main()
