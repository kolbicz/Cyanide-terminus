//
//  AtriaViewController.h
//  Cyanide
//
//  Atria's settings: for all home screen pages, or for one page.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AtriaViewController : UITableViewController
// `settings` and what `onChange` gives are as in tweaks/atria.h.
- (instancetype)initWithSettings:(nullable NSDictionary *)settings onChange:(void (^)(NSDictionary *settings))onChange;
@end

NS_ASSUME_NONNULL_END
