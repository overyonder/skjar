#import <GameController/GameController.h>
#import <Foundation/Foundation.h>
void deliver(GCExtendedGamepad *gp, GCControllerElement *element) {
    NSCAssert(gp.controller.isSnapshot, @"snapshot required");
    NSCAssert(gp.valueChangedHandler != nil, @"missing listener");
    gp.valueChangedHandler(gp, element);
}
