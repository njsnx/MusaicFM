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
- (IBAction)appleMusicSourceChanged:(id)sender;
- (IBAction)appleMusicPlaylistChanged:(id)sender;
- (IBAction)appleMusicLimitChanged:(id)sender;
- (IBAction)refreshAppleMusic:(id)sender;
- (IBAction)cancelAppleMusic:(id)sender;

@end
