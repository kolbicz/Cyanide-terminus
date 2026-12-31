//
//  AtriaViewController.m
//  Cyanide
//

#import "AtriaViewController.h"
#import "Localization/CyanideLanguage.h"
#import "tweaks/atria.h"

static const NSInteger kPages = 15;    // iOS's own limit

@interface ATSliderCell : UITableViewCell
@property (nonatomic, strong) UILabel *name, *value;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, copy) NSDictionary *option;
@property (nonatomic, copy) void (^onEnd)(double value);
@end

static NSString *at_shown_number(NSDictionary *option, double value)
{
    if ([option[@"step"] doubleValue] != 1)
        return [NSNumberFormatter localizedStringFromNumber:@(value) numberStyle:NSNumberFormatterPercentStyle];
    // Rows and columns: 0 leaves them alone.
    if (value == 0 && [option[@"min"] doubleValue] == 0 && [option[@"max"] doubleValue] <= 20) return CyanideLocalized(@"Default");
    return [NSNumberFormatter localizedStringFromNumber:@(value) numberStyle:NSNumberFormatterDecimalStyle];
}

@implementation ATSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier
{
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self) return nil;
    _name = [UILabel new];
    _value = [UILabel new];
    _slider = [UISlider new];
    for (UILabel *label in @[ _name, _value ]) {
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        label.adjustsFontForContentSizeCategory = YES;
    }
    _name.numberOfLines = 0;
    [_value setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_value setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_slider addTarget:self action:@selector(moved) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(ended) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[ _name, _value ]];
    top.spacing = 8;
    UIStackView *all = [[UIStackView alloc] initWithArrangedSubviews:@[ top, _slider ]];
    all.axis = UILayoutConstraintAxisVertical;
    all.spacing = 4;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:all];
    UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [all.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [all.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [all.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [all.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
    ]];
    return self;
}

- (double)rounded
{
    const double step = [self.option[@"step"] doubleValue];
    return round(self.slider.value / step) * step;
}

- (void)show:(double)value
{
    NSString *text = at_shown_number(self.option, value);
    CyanideDisplayVerbatim(^{ self.value.text = text; });
    self.slider.accessibilityValue = text;
}

- (void)moved
{
    [self show:self.rounded];
    // VoiceOver moves it without a touch that ends.
    if (!self.slider.tracking) [self ended];
}

- (void)ended { if (self.onEnd) self.onEnd(self.rounded); }
@end

@interface AtriaViewController () <UIColorPickerViewControllerDelegate, UIFontPickerViewControllerDelegate>
@property (nonatomic, copy) NSDictionary *settings;
@property (nonatomic, copy) void (^onChange)(NSDictionary *);
@property (nonatomic) NSInteger page;                                  // ATAllPages or a page's index
@property (nonatomic, copy) NSArray<NSArray<NSDictionary *> *> *groups;  // the options shown, by section
@property (nonatomic, copy) NSString *colorKey;
@end

@implementation AtriaViewController

- (instancetype)initWithSettings:(NSDictionary *)settings onChange:(void (^)(NSDictionary *))onChange
{
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _settings = atria_clean(settings);
        _onChange = [onChange copy];
        _page = ATAllPages;
        self.title = @"Atria Lite";
        [self findGroups];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [self.tableView registerClass:ATSliderCell.class forCellReuseIdentifier:@"slider"];
}

- (void)findGroups
{
    NSMutableArray<NSMutableArray<NSDictionary *> *> *groups = [NSMutableArray array];
    for (NSDictionary *option in atria_options()) {
        if (self.page >= 0 && ![option[@"page"] boolValue]) continue;
        // The first page has the greeting instead of a title.
        if (self.page == 0 && [option[@"key"] isEqualToString:@"pageLabelText"]) continue;
        if (![groups.lastObject.firstObject[@"group"] isEqualToString:option[@"group"]]) [groups addObject:[NSMutableArray array]];
        [groups.lastObject addObject:option];
    }
    self.groups = groups;
}

- (NSString *)titleOfGroup:(NSString *)group
{
    return @{
        @"grid": CyanideLocalized(@"Grid and Size"),
        @"space": CyanideLocalized(@"Spacing and Margins"),
        @"label": CyanideLocalized(@"Greeting and Titles"),
        @"back": CyanideLocalized(@"Blurred Background"),
        @"icons": CyanideLocalized(@"Icons"),
        @"dock": CyanideLocalized(@"Dock"),
        @"dots": CyanideLocalized(@"Page Dots"),
        @"more": CyanideLocalized(@"Pages and Gestures"),
    }[group];
}

- (NSString *)footerOfGroup:(NSString *)group
{
    return @{
        @"grid": CyanideLocalized(@"A page whose icons or widgets would not fit keeps its rows and columns."),
        @"label": CyanideLocalized(@"%GREETING% becomes Good morning, Good afternoon or Good evening. For the weather, use %TEMPERATURE%, %CONDITION% and %LOCATION%. Titles without a text show the page's number."),
        @"dock": CyanideLocalized(@"These don't change the iPad Dock."),
    }[group];
}

#pragma mark - Changes

- (void)save:(NSDictionary *)settings
{
    NSDictionary *clean = atria_clean(settings);
    if ([clean isEqual:self.settings]) return;
    self.settings = clean;
    if (self.onChange) self.onChange(clean);
}

// nil: back to the default, or for one page to what all pages have.
- (void)setValue:(id)value forOption:(NSString *)key
{
    NSMutableDictionary *settings = [self.settings mutableCopy];
    settings[atria_key(key, self.page)] = value;
    [self save:settings];
    [self.tableView reloadData];
}

- (BOOL)isSet:(NSString *)key { return self.settings[atria_key(key, self.page)] != nil; }

- (void)alert:(NSString *)title message:(NSString *)message
{
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)typeValueOf:(NSDictionary *)option
{
    NSString *key = option[@"key"];
    const BOOL number = [option[@"kind"] isEqualToString:@"number"], percent = number && [option[@"step"] doubleValue] != 1;
    id value = atria_value(self.settings, key, self.page);
    NSNumberFormatter *formatter = [NSNumberFormatter new];
    formatter.numberStyle = NSNumberFormatterDecimalStyle;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:CyanideLocalized(option[@"title"]) message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *field) {
        CyanideDisplayVerbatim(^{
            field.text = number ? [formatter stringFromNumber:percent ? @(round([value doubleValue] * 100)) : value] : value;
        });
        // The number pads have no minus sign.
        field.keyboardType = number ? UIKeyboardTypeNumbersAndPunctuation : UIKeyboardTypeDefault;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    if ([self isSet:key])
        [ac addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive
                                             handler:^(UIAlertAction *action) { [weakSelf setValue:nil forOption:key]; }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = weakAlert.textFields.firstObject.text ?: @"";
        NSNumber *typed = number ? [formatter numberFromString:text] : nil;
        if (number && !typed) return;
        [weakSelf setValue:!number ? text : percent ? @(typed.doubleValue / 100) : typed forOption:key];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)pickColor:(NSDictionary *)option
{
    self.colorKey = option[@"key"];
    UIColorPickerViewController *picker = [UIColorPickerViewController new];
    picker.supportsAlpha = NO;
    picker.selectedColor = [self color:atria_value(self.settings, self.colorKey, self.page)];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (UIColor *)color:(NSString *)hex
{
    unsigned rgb = 0xffffff;
    [[NSScanner scannerWithString:[hex substringFromIndex:[hex hasPrefix:@"#"]]] scanHexInt:&rgb];
    return [UIColor colorWithRed:(rgb >> 16 & 255) / 255.0 green:(rgb >> 8 & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
}

- (void)colorPickerViewController:(UIColorPickerViewController *)picker didSelectColor:(UIColor *)color continuously:(BOOL)continuously
{
    CGFloat c[4] = {0};
    if (continuously || ![color getRed:&c[0] green:&c[1] blue:&c[2] alpha:&c[3]]) return;
    // Wide colors go past 0 and 1.
    for (int i = 0; i < 3; i++) c[i] = round(fmin(fmax(c[i], 0), 1) * 255);
    [self setValue:[NSString stringWithFormat:@"#%02X%02X%02X", (int)c[0], (int)c[1], (int)c[2]] forOption:self.colorKey];
}

- (void)pickFont
{
    UIFontPickerViewControllerConfiguration *configuration = [UIFontPickerViewControllerConfiguration new];
    configuration.includeFaces = YES;
    UIFontPickerViewController *picker = [[UIFontPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)fontPickerViewControllerDidPickFont:(UIFontPickerViewController *)picker
{
    NSString *name = picker.selectedFontDescriptor.postscriptName;
    // The system font has no name an app may ask for.
    [self setValue:name.length && ![name hasPrefix:@"."] ? name : @"" forOption:@"labelFont"];
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)paste
{
    NSDictionary *settings = atria_import(UIPasteboard.generalPasteboard.string);
    if (!settings) {
        [self alert:CyanideLocalized(@"No Layout Found") message:CyanideLocalized(@"Copy a layout from Atria Lite in Cyanide first.")];
        return;
    }
    [self save:settings];
    [self.tableView reloadData];
}

- (void)reset
{
    const BOOL all = self.page < 0;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:all ? CyanideLocalized(@"Reset all of Atria Lite's settings, for every page?")
                                                                            : CyanideLocalized(@"Reset this page's own settings?")
                                                                message:nil preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NSMutableDictionary *settings = [NSMutableDictionary dictionary];
        if (!all)
            for (NSString *key in weakSelf.settings)
                if (![key hasPrefix:atria_key(@"", weakSelf.page)]) settings[key] = weakSelf.settings[key];
        [weakSelf save:settings];
        [weakSelf.tableView reloadData];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - Table

- (NSString *)titleOfPage:(NSInteger)page
{
    return page < 0 ? CyanideLocalized(@"All pages") : [NSString stringWithFormat:CyanideLocalized(@"Page %ld"), (long)page + 1];
}

- (UIButton *)pageButton
{
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSInteger page = ATAllPages; page < kPages; page++) {
        UIAction *item = [UIAction actionWithTitle:[self titleOfPage:page] image:nil identifier:nil handler:^(UIAction *action) {
            weakSelf.page = page;
            [weakSelf findGroups];
            [weakSelf.tableView reloadData];
        }];
        item.state = page == self.page ? UIMenuElementStateOn : UIMenuElementStateOff;
        [items addObject:item];
    }
    UIButtonConfiguration *look = [UIButtonConfiguration plainButtonConfiguration];
    look.title = [self titleOfPage:self.page];
    look.indicator = UIButtonConfigurationIndicatorPopup;
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    button.menu = [UIMenu menuWithChildren:items];
    button.showsMenuAsPrimaryAction = YES;
    [button sizeToFit];
    return button;
}

// Section 0 picks the page; the last one copies, pastes and resets.
- (NSArray<NSDictionary *> *)optionsInSection:(NSInteger)section
{
    return section > 0 && section <= (NSInteger)self.groups.count ? self.groups[section - 1] : nil;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)self.groups.count + 2; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) return 1;
    return [self optionsInSection:section] ? (NSInteger)[self optionsInSection:section].count : 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return [self titleOfGroup:[self optionsInSection:section].firstObject[@"group"] ?: @""];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == 0)
        return self.page < 0 ? CyanideLocalized(@"A page can have its own values: choose it here. Tap a name to type a value or reset it.")
                             : CyanideLocalized(@"What you change here is only for this page. Gray values come from All pages.");
    return [self footerOfGroup:[self optionsInSection:section].firstObject[@"group"] ?: @""];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSDictionary *option = [self optionsInSection:indexPath.section][indexPath.row];
    NSString *key = option[@"key"], *kind = option[@"kind"];
    id value = option ? atria_value(self.settings, key, self.page) : nil;
    UIColor *valueColor = [self isSet:key ?: @""] ? self.view.tintColor : UIColor.secondaryLabelColor;
    __weak typeof(self) weakSelf = self;

    if ([kind isEqualToString:@"number"]) {
        ATSliderCell *cell = [tableView dequeueReusableCellWithIdentifier:@"slider" forIndexPath:indexPath];
        cell.option = option;
        cell.name.text = CyanideLocalized(option[@"title"]);
        cell.value.textColor = valueColor;
        cell.slider.accessibilityLabel = cell.name.text;
        cell.slider.minimumValue = [option[@"min"] floatValue];
        cell.slider.maximumValue = [option[@"max"] floatValue];
        cell.slider.value = [value floatValue];
        [cell show:[value doubleValue]];
        cell.onEnd = ^(double number) { [weakSelf setValue:@(number) forOption:key]; };
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    if (indexPath.section == 0) {
        cell.textLabel.text = @"Settings for";
        cell.accessoryView = [self pageButton];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (!option) {
        cell.textLabel.text = @[ CyanideLocalized(@"Copy Layout"), CyanideLocalized(@"Paste Layout"),
                                 self.page < 0 ? CyanideLocalized(@"Reset All") : CyanideLocalized(@"Reset This Page") ][indexPath.row];
        cell.textLabel.textColor = indexPath.row == 2 ? UIColor.systemRedColor : self.view.tintColor;
        return cell;
    }
    cell.textLabel.text = CyanideLocalized(option[@"title"]);
    cell.textLabel.numberOfLines = 0;
    if ([kind isEqualToString:@"switch"]) {
        UISwitch *toggle = [UISwitch new];
        toggle.on = [value boolValue];
        toggle.accessibilityLabel = cell.textLabel.text;
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
            [weakSelf setValue:@(((UISwitch *)action.sender).on) forOption:key];
        }] forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        // A page's own switch can be tapped back to what all pages have.
        if (self.page < 0 || ![self isSet:key]) cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([kind isEqualToString:@"color"]) {
        UIView *swatch = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 28, 28)];
        swatch.backgroundColor = [self color:value];
        swatch.layer.cornerRadius = 14;
        swatch.layer.borderWidth = 1;
        swatch.layer.borderColor = UIColor.systemGray3Color.CGColor;
        cell.accessoryView = swatch;
        cell.accessibilityValue = value;
    } else {
        NSString *shown = [value length] ? value : [kind isEqualToString:@"font"] ? CyanideLocalized(@"System Font") : CyanideLocalized(@"Page number");
        CyanideDisplayVerbatim(^{ cell.detailTextLabel.text = shown; });
        cell.detailTextLabel.textColor = valueColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) return;
    NSDictionary *option = [self optionsInSection:indexPath.section][indexPath.row];
    NSString *kind = option[@"kind"];
    if (!option) {
        if (indexPath.row == 0) {
            UIPasteboard.generalPasteboard.string = atria_export(self.settings);
            [self alert:CyanideLocalized(@"Layout Copied") message:CyanideLocalized(@"Paste it in a message or a note to share or keep it.")];
        } else if (indexPath.row == 1) [self paste];
        else [self reset];
    }
    else if ([kind isEqualToString:@"color"]) [self pickColor:option];
    else if ([kind isEqualToString:@"font"]) [self pickFont];
    else if (![kind isEqualToString:@"switch"]) [self typeValueOf:option];
    else if (self.page >= 0 && [self isSet:option[@"key"]]) [self setValue:nil forOption:option[@"key"]];
}

@end
