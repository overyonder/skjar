#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <GameController/GameController.h>
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSLog(@"GPU %@, display %@, screens %zu", dev.name, NSScreen.mainScreen, NSScreen.screens.count);
        if (!dev || !NSScreen.mainScreen) return 2;
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(48,48,320,180) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = dev;
        w.contentView.layer = layer;
        w.contentView.wantsLayer = YES;
        [w makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        [CATransaction flush];
        id<MTLCommandQueue> q = [dev newCommandQueue];
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable || !q) return 3;
        MTLRenderPassDescriptor *desc = [MTLRenderPassDescriptor renderPassDescriptor];
        desc.colorAttachments[0].texture = drawable.texture;
        desc.colorAttachments[0].clearColor = MTLClearColorMake(1,0.5,0,1);
        desc.colorAttachments[0].loadAction = MTLLoadActionClear;
        desc.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> cmd = [q commandBuffer];
        [[cmd renderCommandEncoderWithDescriptor:desc] endEncoding];
        [cmd presentDrawable:drawable];
        [cmd commit];
        [cmd waitUntilCompleted];
        GCController *pad = [GCController controllerWithExtendedGamepad];
        [pad.extendedGamepad.buttonA setValue:1];
        NSLog(@"Metal status %lu, error %@, gamepad %d, controllers %zu", (unsigned long)cmd.status, cmd.error, pad.extendedGamepad.buttonA.isPressed, GCController.controllers.count);
        return (cmd.status == MTLCommandBufferStatusCompleted && pad.extendedGamepad.buttonA.isPressed) ? 0 : 4;
    }
}
