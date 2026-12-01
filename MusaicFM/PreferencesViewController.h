//
//  Preferences.h
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import <Cocoa/Cocoa.h>

@interface PreferencesViewController : NSWindowController
- (void)reloadSettings;
- (IBAction)didSelectService:(NSButton *)sender;
- (IBAction)serviceSourceChanged:(id)sender;
- (IBAction)refreshSelectedService:(id)sender;
- (IBAction)cancelSelectedService:(id)sender;
- (IBAction)artworkChangesChanged:(id)sender;
- (IBAction)artworkTransitionChanged:(id)sender;
- (IBAction)chooseArtworkTransitions:(id)sender;
- (IBAction)applyArtworkTransitions:(id)sender;
- (IBAction)cancelArtworkTransitions:(id)sender;
- (IBAction)transitionMixChanged:(id)sender;
- (IBAction)appleMusicSourceChanged:(id)sender;
- (IBAction)appleMusicPlaylistChanged:(id)sender;
- (IBAction)appleMusicLimitChanged:(id)sender;
- (IBAction)refreshAppleMusic:(id)sender;
- (IBAction)cancelAppleMusic:(id)sender;

@end
