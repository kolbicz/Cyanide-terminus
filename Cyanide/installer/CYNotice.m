//
//  CYNotice.m
//  Cyanide
//

#import "CYNotice.h"
#import "../Localization/CyanideLanguage.h"

@interface CYNoticeTextView : UITextView
@end

@implementation CYNoticeTextView

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
    __block BOOL inside = NO;
    [self.attributedText enumerateAttribute:NSLinkAttributeName inRange:NSMakeRange(0, self.attributedText.length)
                                    options:0 usingBlock:^(id link, NSRange range, BOOL *stop) {
        if (!link) return;
        UITextPosition *start = [self positionFromPosition:self.beginningOfDocument offset:(NSInteger)range.location];
        UITextPosition *end = start ? [self positionFromPosition:start offset:(NSInteger)range.length] : nil;
        UITextRange *place = end ? [self textRangeFromPosition:start toPosition:end] : nil;
        for (UITextSelectionRect *r in place ? [self selectionRectsForRange:place] : @[])
            if (CGRectContainsPoint(CGRectInset(r.rect, -8, -10), point)) inside = YES;
        *stop = inside;
    }];
    return inside;
}

@end

static NSAttributedString *notice_text(NSString *text)
{
    NSArray<NSString *> *paragraphs = [text componentsSeparatedByString:@"\n\n"];
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.paragraphSpacing = 6;
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc]
        initWithString:[paragraphs componentsJoinedByString:@"\n"]
            attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.labelColor,
                          NSParagraphStyleAttributeName: style }];
    if (paragraphs.count > 1)
        [out addAttribute:NSFontAttributeName value:[UIFont systemFontOfSize:font.pointSize weight:UIFontWeightSemibold]
                    range:NSMakeRange(0, paragraphs.firstObject.length)];
    NSDataDetector *links = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil];
    [links enumerateMatchesInString:out.string options:0 range:NSMakeRange(0, out.length)
                         usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
        NSURLComponents *url = [NSURLComponents componentsWithURL:match.URL resolvingAgainstBaseURL:NO];
        if ([url.scheme isEqualToString:@"http"]) url.scheme = @"https";   // written without a scheme
        if ([url.scheme isEqualToString:@"https"]) [out addAttribute:NSLinkAttributeName value:url.URL range:match.range];
    }];
    return out;
}

@implementation CYNoticeView {
    NSString *_text;
    CYNoticeTextView *_label;
}

- (instancetype)initWithText:(NSString *)text
{
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _text = [text copy];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark.triangle.fill"]];
    icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleTitle3];
    icon.tintColor = UIColor.systemOrangeColor;
    icon.contentMode = UIViewContentModeCenter;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [icon setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _label = [CYNoticeTextView new];
    _label.editable = NO;
    _label.scrollEnabled = NO;
    _label.backgroundColor = UIColor.clearColor;
    _label.textContainerInset = UIEdgeInsetsZero;
    _label.textContainer.lineFragmentPadding = 0;
    _label.linkTextAttributes = @{ NSForegroundColorAttributeName: UIColor.systemBlueColor };
    _label.attributedText = notice_text(_text);
    _label.translatesAutoresizingMaskIntoConstraints = NO;

    [self addSubview:icon];
    [self addSubview:_label];
    NSLayoutConstraint *bottom = [_label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-14];
    bottom.priority = UILayoutPriorityRequired - 1;   // against a cell's first, provisional height
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [icon.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [_label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
        [_label.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],
        bottom,
    ]];
    return self;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    if (![previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory])
        _label.attributedText = notice_text(_text);
}

@end

UITableViewCell *CYNoticeCell(NSString *text)
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    CYNoticeView *notice = [[CYNoticeView alloc] initWithText:text];
    notice.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:notice];
    [NSLayoutConstraint activateConstraints:@[
        [notice.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
        [notice.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
        [notice.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
        [notice.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
    ]];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

#pragma mark - Card above a table

static const CGFloat kCardAbove = 8, kCardBelow = 18;

@interface CYNoticeCard : UIView
@property (nonatomic, strong) CYNoticeView *notice;
@end

@implementation CYNoticeCard

// A table doesn't size its header view: the height follows the width here, and
// the card has the margins of the sections below it.
- (void)layoutSubviews
{
    [super layoutSubviews];
    UITableView *table = (UITableView *)self.superview;
    if (![table isKindOfClass:UITableView.class]) return;
    UIEdgeInsets margins = table.layoutMargins;
    CGFloat width = self.bounds.size.width - margins.left - margins.right;
    if (width <= 0) return;
    CGFloat height = ceil([self.notice systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                                     withHorizontalFittingPriority:UILayoutPriorityRequired
                                           verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height);
    self.notice.frame = CGRectMake(margins.left, kCardAbove, width, height);
    CGFloat needed = kCardAbove + height + kCardBelow;
    if (fabs(self.bounds.size.height - needed) < 0.5) return;
    CGRect frame = self.frame;
    frame.size.height = needed;
    self.frame = frame;
    table.tableHeaderView = self;
}

@end

void CYShowNotice(UITableView *table, NSString *text)
{
    if (!text.length) {
        if ([table.tableHeaderView isKindOfClass:CYNoticeCard.class]) table.tableHeaderView = nil;
        return;
    }
    CYNoticeCard *card = [[CYNoticeCard alloc] initWithFrame:CGRectMake(0, 0, table.bounds.size.width, 80)];
    card.notice = [[CYNoticeView alloc] initWithText:text];
    card.notice.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    card.notice.layer.cornerCurve = kCACornerCurveContinuous;
    card.notice.layer.cornerRadius = 10;
    if (@available(iOS 26.0, *)) card.notice.layer.cornerRadius = 26;
    [card addSubview:card.notice];
    table.tableHeaderView = card;
    [card layoutIfNeeded];
    // It is about what was just tapped, maybe far down the list.
    if (table.window)
        [table setContentOffset:CGPointMake(table.contentOffset.x, -table.adjustedContentInset.top) animated:YES];
}

static void CYWarnJinsb(UIViewController *screen, NSString *title, NSString *message, NSString *accept, void (^proceed)(void))
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:accept style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) { proceed(); }]];
    // A source has to be loaded first; by then another tab or a sheet can be in front.
    UIViewController *front = screen.tabBarController ?: screen;
    while (front.presentedViewController && !front.presentedViewController.isBeingDismissed) front = front.presentedViewController;
    [front presentViewController:alert animated:YES completion:nil];
}

void CYWarnJinsbSource(UIViewController *screen, NSString *name, void (^proceed)(void))
{
    NSString *text = CyanideLocalized(@"%@ is a JINSB repository.\n\nJINSB tweak support for Cyanide is still in development. Using tweaks from this source may cause issues such as Springboard crashes, as well as break functionality of other tweaks. Use with caution!\n\nProceed?");
    CYWarnJinsb(screen, @"JINSB Repository", [NSString stringWithFormat:text, name], @"Add", proceed);
}

void CYWarnJinsbTweak(UIViewController *screen, NSString *name, NSString *accept, void (^proceed)(void))
{
    NSString *text = CyanideLocalized(@"%@ is a JINSB tweak.\n\nJINSB tweak support for Cyanide is still in development. Using this tweak may cause issues such as Springboard crashes, as well as break functionality of other tweaks. Use with caution!\n\nProceed?");
    CYWarnJinsb(screen, @"JINSB Tweak", [NSString stringWithFormat:text, name], accept, proceed);
}

@implementation CYToolTableViewController

- (void)setStatus:(NSString *)status
{
    _problem = nil;
    _status = [status copy];
    CYShowNotice(self.tableView, nil);
}

- (void)setProblem:(NSString *)problem
{
    _status = nil;
    _problem = [problem copy];
    CYShowNotice(self.tableView, problem.length ? CyanideLocalized(problem) : nil);
}

@end
