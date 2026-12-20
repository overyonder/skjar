#+test
package platform

import "core:testing"
import NS "vendor:darwin/AppKit"
import GC "vendor:darwin/GameController"

@(private)
snapshot_reports :: proc(t: ^testing.T, stream: ^Pad_Stream) {
	NS.scoped_autoreleasepool()
	controller := GC.Controller.controllerWithExtendedGamepad()
	g := controller->extendedGamepad()
	g->buttonA()->setValue(1)
	prev := mac_report(controller, .Xbox, {})
	testing.expect(
		t,
		prev.connected &&
		prev.pressed == {} &&
		prev.held == {.South},
	)
	g->buttonA()->setValue(0)
	g->buttonX()->setValue(1)
	tap := mac_report(controller, .Xbox, prev)
	publish_report(stream, 0, tap, true)
	g->buttonX()->setValue(0)
	stick := g->rightThumbstick()
	stick->xAxis()->setValue(1)
	stick->yAxis()->setValue(1)
	publish_report(
		stream,
		0,
		mac_report(controller, .Xbox, tap),
		true,
	)
}
