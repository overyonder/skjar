package platform

import "core:os"

// The desktop handler can stay attached to the browser.
// The caller owns the child and must reap it.
open_link :: proc(
	child: ^os.Process,
	url: string,
	_: bool,
) -> bool {
	err: os.Error
	child^, err = os.process_start(
		{command = {"xdg-open", url}, stderr = os.stderr},
	)
	if err != nil do say("Could not start xdg-open:", os.error_string(err))
	return err == nil
}
