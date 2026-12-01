//
//  MusaicFMView.h
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import <ScreenSaver/ScreenSaver.h>

@interface MusaicFMView : ScreenSaverView

-(void)prepareLayout;
- (void)fetchData;
// Completes once on the main thread, including cancellation when replaced or stopped.
- (void)refreshArtworkWithCompletion:(void (^)(NSArray *artworks, NSError *error))completion;

@end
