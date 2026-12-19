#+test
package skjar

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "platform"

// Compare asynchronous selection and prefix completion with the
// actual directory, including duplicate prefixes and hidden names.
@(test)
directory_selection :: proc(t: ^testing.T) {
	root, err := os.make_directory_temp(
		"",
		"skjar-picker-*",
		context.allocator,
	)
	if !testing.expect(t, err == nil) do return
	defer delete(root)
	defer testing.expect(t, os.remove_all(root) == nil)
	for name in ([?]string{"dossier", "data", "Draft", "Notes", ".old"}) {
		if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", root, name)) == nil) do return
	}
	for name in ([?]string{"one.log", "data.txt", "read.txt", "Déjà.txt", ".dot.txt", "x.txt"}) {
		if !testing.expect(t, os.write_entire_file(fmt.tprintf("%s/%s", root, name), nil) == nil) do return
	}
	w: platform.Window
	d: Directory
	defer close_directory(&d)
	open_directory(
		&d,
		root,
		{files = true, suffix = ".txt", preferred = "x.txt"},
		&w,
	)
	start := time.tick_now()
	for !update_directory(&d) && d.pending && time.tick_since(start) < 5 * time.Second do thread.yield()
	if !testing.expect(t, !d.pending && d.issue == "" && len(d.rows) > 0) do return
	testing.expect(t, d.entries[d.rows[0]].name == "x.txt")
	all, problem := os.read_all_directory_by_path(
		root,
		context.allocator,
	)
	if !testing.expect(t, problem == nil) do return
	defer os.file_info_slice_delete(all, context.allocator)
	for prefix in ([?]string{"d", "DA", ".", "dé", ""}) {
		filter_directory(&d, prefix)
		count := 0
		for &entry in all {
			name := entry.name
			if entry.type != .Directory && !strings.has_suffix(name, ".txt") do continue
			if name[0] == '.' && prefix == "" do continue
			if len(prefix) > len(name) || !strings.equal_fold(name[:len(prefix)], prefix) do continue
			count += 1
			match := 0
			for index in d.rows do if d.entries[index].fullpath == entry.fullpath do match += 1
			testing.expect(t, match == 1)
		}
		testing.expect(t, len(d.rows) == count)
	}
}
