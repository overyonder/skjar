package skjar

import "core:os"
import "core:slice"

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
