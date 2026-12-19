package skjar

import "core:os"
import "core:slice"
import "core:strings"

// A picker owns its directory listing until it changes folder.
read_folder :: proc(dir: string) -> ([]os.File_Info, os.Error) {
	files, err := os.read_all_directory_by_path(
		dir,
		context.allocator,
	)
	if err != nil do return nil, err
	slice.sort_by(files, proc(a, b: os.File_Info) -> bool {
			if a.type != b.type do return a.type > b.type
			return a.name < b.name
		})
	return files, nil
}

// Build the picker index once on opening a folder. A blank suffix
// selects directories only. A preferred file sorts ahead of its peers.
folder_rows :: proc(
	rows: ^[dynamic]int,
	files: []os.File_Info,
	suffix: string,
	preferred := "",
) {
	clear(rows)
	if preferred != "" {
		for f, i in files {
			if f.type == .Regular && f.name == preferred do append(rows, i)
		}
	}
	for f, i in files {
		if f.type == .Directory {
			if preferred == "" do append(rows, i)
		} else if f.type == .Regular &&
		   suffix != "" &&
		   f.name != preferred &&
		   strings.has_suffix(f.name, suffix) {
			append(rows, i)
		}
	}
	if preferred != "" {
		for f, i in files do if f.type == .Directory do append(rows, i)
	}
}
