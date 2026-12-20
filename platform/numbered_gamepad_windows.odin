package platform

import "core:strings"
import w "core:sys/windows"

// Unknown USB pads describe usages, not labels or face positions.
// Bind button numbers in numeric order and display those numbers.
// Keep the descriptor and axis limits for the life of the device.
Numbered_Pad :: struct {
	descriptor: []byte,
	values:     [7]HID_Value,
	buttons:    Pad_Buttons,
	hat:        u8,
	axes:       [6]i64,
}

HID_Value :: struct {
	link, bits: u16,
	min, max:   i32,
}

@(private)
PAD_USAGES := [7]w.USAGE {
	w.HID_USAGE_GENERIC_X,
	w.HID_USAGE_GENERIC_Y,
	w.HID_USAGE_GENERIC_Z,
	w.HID_USAGE_GENERIC_RX,
	w.HID_USAGE_GENERIC_RY,
	w.HID_USAGE_GENERIC_RZ,
	w.HID_USAGE_GENERIC_HATSWITCH,
}

@(private)
numbered_pad :: proc(device: w.HANDLE) -> ^Numbered_Pad {
	// Windows exposes XInput devices through both APIs.
	id: [512]u16
	size := u32(len(id))
	count := w.GetRawInputDeviceInfoW(
		device,
		w.RIDI_DEVICENAME,
		&id,
		&size,
	)
	if count == 0 || count > len(id) do return nil
	name: [3 * len(id)]u8
	path := strings.to_upper(
		w.utf16_to_utf8(name[:], id[:count]),
		context.temp_allocator,
	)
	if strings.contains(path, "IG_") || strings.contains(path, "{EC87F1E3-C13B-4100-B5F7-8B84D54260CB}") do return nil

	size = 0
	if w.GetRawInputDeviceInfoW(device, w.RIDI_PREPARSEDDATA, nil, &size) != 0 || size == 0 do return nil
	bytes := make([]byte, size)
	info := w.PHIDP_PREPARSED_DATA(raw_data(bytes))
	caps: w.HIDP_CAPS
	if w.GetRawInputDeviceInfoW(
		   device,
		   w.RIDI_PREPARSEDDATA,
		   info,
		   &size,
	   ) !=
		   u32(len(bytes)) ||
	   w.HidP_GetCaps(info, &caps) != w.HIDP_STATUS_SUCCESS ||
	   caps.NumberInputButtonCaps == 0 {
		delete(bytes)
		return nil
	}
	d := new(Numbered_Pad)
	d.descriptor, d.hat = bytes, 8
	length := caps.NumberInputValueCaps
	if length == 0 do return d
	values := make(
		[]w.HIDP_VALUE_CAPS,
		length,
		context.temp_allocator,
	)
	if w.HidP_GetValueCaps(.Input, &values[0], &length, info) != w.HIDP_STATUS_SUCCESS do return d
	for c in values[:length] {
		if c.UsagePage != w.HID_USAGE_PAGE_GENERIC ||
		   !c.IsAbsolute ||
		   c.BitSize == 0 ||
		   c.BitSize > 32 ||
		   c.LogicalMax <= c.LogicalMin {
			continue
		}
		for usage, i in PAD_USAGES {
			if c.IsRange {
				if usage < c.Range.UsageMin || usage > c.Range.UsageMax do continue
			} else if usage != c.NotRange.Usage do continue
			d.values[i] = {
				c.LinkCollection,
				c.BitSize,
				c.LogicalMin,
				c.LogicalMax,
			}
		}
	}
	return d
}

free_numbered_pad :: proc(d: ^Numbered_Pad) {
	if d == nil do return
	delete(d.descriptor)
	free(d)
}

@(private)
numbered_report :: proc(
	d: ^Numbered_Pad,
	data: []byte,
) -> (
	held: Pad_Buttons,
	hat: u8,
	axes: [4]i64,
	ok: bool,
) {
	if d == nil || len(data) == 0 do return
	info := w.PHIDP_PREPARSED_DATA(raw_data(d.descriptor))
	report, size := w.PCHAR(raw_data(data)), u32(len(data))
	buttons: [128]w.USAGE
	count := u32(len(buttons))
	if w.HidP_GetUsages(
		   .Input,
		   w.HID_USAGE_PAGE_BUTTON,
		   0,
		   &buttons[0],
		   &count,
		   info,
		   report,
		   size,
	   ) ==
	   w.HIDP_STATUS_SUCCESS {
		keys := [?]Pad_Button {
			.South,
			.East,
			.West,
			.North,
			.Previous,
			.Next,
			.Left_Trigger,
			.Right_Trigger,
			.Select,
			.Start,
			.Left_Stick,
			.Right_Stick,
		}
		d.buttons, ok = {}, true
		for usage in buttons[:count] {
			if usage > 0 && usage <= len(keys) do d.buttons += {keys[usage - 1]}
		}
	}
	// Reports may carry only a subset of the axes. Leave values
	// from other report IDs intact until their next update.
	for c, i in d.values {
		if c.bits == 0 do continue
		raw: u32
		if w.HidP_GetUsageValue(.Input, 1, c.link, PAD_USAGES[i], &raw, info, report, size) != w.HIDP_STATUS_SUCCESS do continue
		ok = true
		value := i64(raw)
		if c.min < 0 do value = i64(i32(raw << (32 - c.bits)) >> (32 - c.bits))
		span := i64(c.max) - i64(c.min)
		offset := value - i64(c.min)
		if i == 6 {
			d.hat =
				offset >= 0 && offset <= span ? u8(8 * offset / (span + 1)) : 8
		} else {
			d.axes[i] = clamp(
				(offset * 2 - span) * 32768 / span,
				-32768,
				32768,
			)
		}
	}
	held, hat = d.buttons, d.hat
	axes[0], axes[1] = d.axes[0], d.axes[1]
	if d.values[3].bits != 0 && d.values[4].bits != 0 {
		axes[2], axes[3] = d.axes[3], d.axes[4]
	} else if d.values[2].bits != 0 && d.values[5].bits != 0 {
		axes[2], axes[3] = d.axes[2], d.axes[5]
	}
	return
}
