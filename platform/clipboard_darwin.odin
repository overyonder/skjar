#+private
package platform

import NS "vendor:darwin/AppKit"

read_clipboard :: proc(user: rawptr) -> string {
	NS.scoped_autoreleasepool()
	p := NS.Pasteboard.generalPasteboard()
	s := p->stringForType(NS.PasteboardTypeString)
	if s == nil do return ""
	return store_paste((^Window)(user), s->odinString())
}

write_clipboard :: proc(_: rawptr, text: string) -> bool {
	NS.scoped_autoreleasepool()
	s := NS.String.alloc()->initWithBytes(
		raw_data(text),
		NS.UInteger(len(text)),
		NS.UTF8StringEncoding,
	)
	if s == nil do return false
	defer s->release()
	p := NS.Pasteboard.generalPasteboard()
	p->clearContents()
	return p->setString(s, NS.PasteboardTypeString)
}
