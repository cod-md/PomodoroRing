#import "PRModels.h"
#import <notify.h>

NSString * const kPRPrefsPath = @"/var/mobile/Library/Preferences/com.codmd.pomodororing.json";
NSString * const kPRStatsPath = @"/var/mobile/Library/Preferences/com.codmd.pomodororing.stats.json";
NSString * const kPRReloadNotification = @"com.codmd.pomodororing/reload";
NSString * const kPROpenEditorNotification = @"com.codmd.pomodororing/open-editor";
NSString * const kPRResetPositionNotification = @"com.codmd.pomodororing/reset-position";

static double PRClampDouble(double v, double lo, double hi) {
    if (!isfinite(v)) return lo;
    return fmin(hi, fmax(lo, v));
}

void PRPostDarwinNotification(NSString *name) {
    if (name.length == 0) return;
    notify_post(name.UTF8String);
}

NSArray<NSString *> *PRPaletteHexColors(void) {
    return @[
        @"#FF6B6B", // Coral Red
        @"#4ECDC4", // Teal
        @"#FFE66D", // Warm Yellow
        @"#7C5CFC", // Violet
        @"#34C759", // Mint Green
        @"#FF9F0A", // Amber Orange
        @"#0A84FF", // Sky Blue
        @"#FF375F", // Rose Pink
        @"#64D2FF", // Ice Cyan
        @"#BF5AF2", // Soft Purple
    ];
}

UIColor *PRColorFromHex(NSString *hexString, CGFloat alpha) {
    NSString *clean = [[hexString ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                       stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (clean.length == 3) {
        unichar r = [clean characterAtIndex:0];
        unichar g = [clean characterAtIndex:1];
        unichar b = [clean characterAtIndex:2];
        clean = [NSString stringWithFormat:@"%C%C%C%C%C%C", r, r, g, g, b, b];
    }
    if (clean.length != 6) {
        return [UIColor colorWithRed:0.30 green:0.80 blue:0.77 alpha:alpha];
    }
    unsigned int rgb = 0;
    NSScanner *scanner = [NSScanner scannerWithString:clean];
    if (![scanner scanHexInt:&rgb]) {
        return [UIColor colorWithRed:0.30 green:0.80 blue:0.77 alpha:alpha];
    }
    CGFloat red = ((rgb >> 16) & 0xFF) / 255.0;
    CGFloat green = ((rgb >> 8) & 0xFF) / 255.0;
    CGFloat blue = (rgb & 0xFF) / 255.0;
    return [UIColor colorWithRed:red green:green blue:blue alpha:alpha];
}

NSString *PRHexFromColor(UIColor *color) {
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) {
        return @"#4ECDC4";
    }
    int ri = (int)llround(PRClampDouble(r, 0.0, 1.0) * 255.0);
    int gi = (int)llround(PRClampDouble(g, 0.0, 1.0) * 255.0);
    int bi = (int)llround(PRClampDouble(b, 0.0, 1.0) * 255.0);
    return [NSString stringWithFormat:@"#%02X%02X%02X", ri, gi, bi];
}

NSString *PRFormatDuration(NSTimeInterval seconds) {
    NSInteger total = MAX(0, (NSInteger)ceil(seconds));
    NSInteger hrs = total / 3600;
    NSInteger mins = (total % 3600) / 60;
    NSInteger secs = total % 60;
    if (hrs > 0) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hrs, (long)mins, (long)secs];
    }
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)mins, (long)secs];
}

@implementation PRSegment

+ (instancetype)segmentWithName:(NSString *)name
                       colorHex:(NSString *)hex
                   studyMinutes:(double)studyMinutes
                   breakMinutes:(double)breakMinutes
                   customWeight:(double)customWeight {
    PRSegment *seg = [[PRSegment alloc] init];
    seg.segmentId = [NSUUID UUID].UUIDString;
    seg.name = name.length > 0 ? name : @"Part";
    seg.colorHex = hex.length > 0 ? hex.uppercaseString : @"#4ECDC4";
    seg.studyMinutes = PRClampDouble(studyMinutes, 0.5, 240.0);
    seg.breakMinutes = PRClampDouble(breakMinutes, 0.0, 120.0);
    seg.customWeight = PRClampDouble(customWeight, 0.0, 1000.0);
    return seg;
}

- (double)totalMinutes {
    return MAX(0.5, self.studyMinutes + self.breakMinutes);
}

- (double)effectiveWeight {
    return self.customWeight > 0.01 ? self.customWeight : [self totalMinutes];
}

- (UIColor *)uiColor {
    return PRColorFromHex(self.colorHex, 1.0);
}

- (id)copyWithZone:(NSZone *)zone {
    PRSegment *copy = [[PRSegment allocWithZone:zone] init];
    copy.segmentId = [self.segmentId copy];
    copy.name = [self.name copy];
    copy.colorHex = [self.colorHex copy];
    copy.studyMinutes = self.studyMinutes;
    copy.breakMinutes = self.breakMinutes;
    copy.customWeight = self.customWeight;
    return copy;
}

- (NSDictionary *)toDictionary {
    return @{
        @"segmentId": self.segmentId ?: [NSUUID UUID].UUIDString,
        @"name": self.name ?: @"Part",
        @"colorHex": self.colorHex ?: @"#4ECDC4",
        @"studyMinutes": @(self.studyMinutes),
        @"breakMinutes": @(self.breakMinutes),
        @"customWeight": @(self.customWeight),
    };
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    NSString *name = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : @"Part";
    NSString *hex = [dict[@"colorHex"] isKindOfClass:[NSString class]] ? dict[@"colorHex"] : @"#4ECDC4";
    double study = [dict[@"studyMinutes"] respondsToSelector:@selector(doubleValue)] ? [dict[@"studyMinutes"] doubleValue] : 25.0;
    double brk = [dict[@"breakMinutes"] respondsToSelector:@selector(doubleValue)] ? [dict[@"breakMinutes"] doubleValue] : 5.0;
    double weight = [dict[@"customWeight"] respondsToSelector:@selector(doubleValue)] ? [dict[@"customWeight"] doubleValue] : 0.0;
    PRSegment *seg = [PRSegment segmentWithName:name colorHex:hex studyMinutes:study breakMinutes:brk customWeight:weight];
    if ([dict[@"segmentId"] isKindOfClass:[NSString class]] && [dict[@"segmentId"] length] > 0) {
        seg.segmentId = dict[@"segmentId"];
    }
    return seg;
}

@end

@implementation PRRingPreset

+ (instancetype)defaultSecondaryPreset {
    PRRingPreset *p = [[PRRingPreset alloc] init];
    p.name = @"Preset 2";
    p.showStudyBreakSplit = YES;
    p.centerTextMode = PRCenterTextModeNone;
    p.overallOpacity = 0.62;
    p.fillOpacity = 0.10;
    p.diameter = 152.0;
    p.ringThickness = 18.0;
    p.startAngleDeg = 0.0;
    p.gapDegrees = 3.0;
    p.segments = [NSMutableArray arrayWithObjects:
                  [PRSegment segmentWithName:@"Block 1" colorHex:@"#0A84FF" studyMinutes:50 breakMinutes:10 customWeight:0],
                  [PRSegment segmentWithName:@"Block 2" colorHex:@"#34C759" studyMinutes:50 breakMinutes:10 customWeight:0],
                  nil];
    return p;
}

- (id)copyWithZone:(NSZone *)zone {
    PRRingPreset *copy = [[PRRingPreset allocWithZone:zone] init];
    copy.name = [self.name copy];
    copy.showStudyBreakSplit = self.showStudyBreakSplit;
    copy.centerTextMode = self.centerTextMode;
    copy.overallOpacity = self.overallOpacity;
    copy.fillOpacity = self.fillOpacity;
    copy.diameter = self.diameter;
    copy.ringThickness = self.ringThickness;
    copy.startAngleDeg = self.startAngleDeg;
    copy.gapDegrees = self.gapDegrees;
    copy.segments = [[NSMutableArray alloc] initWithArray:self.segments copyItems:YES];
    return copy;
}

- (NSDictionary *)toDictionary {
    NSMutableArray *segs = [NSMutableArray arrayWithCapacity:self.segments.count];
    for (PRSegment *s in self.segments) {
        [segs addObject:[s toDictionary]];
    }
    return @{
        @"name": self.name.length > 0 ? self.name : @"Preset",
        @"showStudyBreakSplit": @(self.showStudyBreakSplit),
        @"centerTextMode": @(self.centerTextMode),
        @"overallOpacity": @(self.overallOpacity),
        @"fillOpacity": @(self.fillOpacity),
        @"diameter": @(self.diameter),
        @"ringThickness": @(self.ringThickness),
        @"startAngleDeg": @(self.startAngleDeg),
        @"gapDegrees": @(self.gapDegrees),
        @"segments": segs,
    };
}

+ (instancetype)fromDictionary:(NSDictionary *)dict fallbackName:(NSString *)fallbackName {
    PRRingPreset *p = [PRRingPreset defaultSecondaryPreset];
    p.name = fallbackName.length > 0 ? fallbackName : @"Preset";
    if (![dict isKindOfClass:[NSDictionary class]]) return p;

    if ([dict[@"name"] isKindOfClass:[NSString class]] && [dict[@"name"] length] > 0) {
        p.name = dict[@"name"];
    }
    if (dict[@"showStudyBreakSplit"]) p.showStudyBreakSplit = [dict[@"showStudyBreakSplit"] boolValue];
    if (dict[@"centerTextMode"]) p.centerTextMode = (PRCenterTextMode)[dict[@"centerTextMode"] integerValue];
    if (dict[@"overallOpacity"]) p.overallOpacity = PRClampDouble([dict[@"overallOpacity"] doubleValue], 0.05, 1.0);
    if (dict[@"fillOpacity"]) p.fillOpacity = PRClampDouble([dict[@"fillOpacity"] doubleValue], 0.0, 0.70);
    if (dict[@"diameter"]) p.diameter = PRClampDouble([dict[@"diameter"] doubleValue], 72.0, 340.0);
    if (dict[@"ringThickness"]) p.ringThickness = PRClampDouble([dict[@"ringThickness"] doubleValue], 4.0, MIN(44.0, p.diameter * 0.42));
    if (dict[@"startAngleDeg"]) {
        double ang = fmod([dict[@"startAngleDeg"] doubleValue], 360.0);
        if (ang < 0) ang += 360.0;
        p.startAngleDeg = ang;
    }
    if (dict[@"gapDegrees"]) p.gapDegrees = PRClampDouble([dict[@"gapDegrees"] doubleValue], 0.0, 12.0);
    if ([dict[@"segments"] isKindOfClass:[NSArray class]]) {
        NSMutableArray<PRSegment *> *parsed = [NSMutableArray array];
        for (id item in dict[@"segments"]) {
            if ([item isKindOfClass:[NSDictionary class]]) {
                [parsed addObject:[PRSegment fromDictionary:(NSDictionary *)item]];
            }
        }
        if (parsed.count > 0) {
            p.segments = parsed;
        }
    }
    return p;
}

@end

@implementation PRConfig

+ (instancetype)defaultConfig {
    PRConfig *cfg = [[PRConfig alloc] init];
    cfg.enabled = YES;
    cfg.touchThrough = NO;
    cfg.loopCycle = YES;
    cfg.showStudyBreakSplit = YES;
    cfg.soundEnabled = YES;
    cfg.hapticEnabled = YES;
    cfg.homeHoldToggleEnabled = YES;
    cfg.centerTextMode = PRCenterTextModeTimeAndPhase;

    cfg.overallOpacity = 0.58;
    cfg.fillOpacity = 0.14;
    cfg.diameter = 152.0;
    cfg.ringThickness = 18.0;
    cfg.startAngleDeg = 0.0; // 0 = 12 o'clock
    cfg.gapDegrees = 3.0;

    cfg.centerXRatio = 0.86;
    cfg.centerYRatio = 0.24;

    cfg.segments = [NSMutableArray arrayWithObjects:
                    [PRSegment segmentWithName:@"Focus 1" colorHex:@"#FF6B6B" studyMinutes:25 breakMinutes:5 customWeight:0],
                    [PRSegment segmentWithName:@"Focus 2" colorHex:@"#4ECDC4" studyMinutes:25 breakMinutes:5 customWeight:0],
                    [PRSegment segmentWithName:@"Focus 3" colorHex:@"#FFE66D" studyMinutes:25 breakMinutes:5 customWeight:0],
                    [PRSegment segmentWithName:@"Deep" colorHex:@"#7C5CFC" studyMinutes:45 breakMinutes:15 customWeight:0],
                    nil];
    cfg.activePresetIndex = 0;
    cfg.presets = [NSMutableArray array];
    [cfg ensureTwoPresets];
    return cfg;
}

- (void)normalize {
    self.overallOpacity = PRClampDouble(self.overallOpacity, 0.05, 1.0);
    self.fillOpacity = PRClampDouble(self.fillOpacity, 0.0, 0.70);
    self.diameter = PRClampDouble(self.diameter, 72.0, 340.0);
    self.ringThickness = PRClampDouble(self.ringThickness, 4.0, MIN(44.0, self.diameter * 0.42));
    self.startAngleDeg = fmod(self.startAngleDeg, 360.0);
    if (self.startAngleDeg < 0) self.startAngleDeg += 360.0;
    self.gapDegrees = PRClampDouble(self.gapDegrees, 0.0, 12.0);
    self.centerXRatio = PRClampDouble(self.centerXRatio, 0.05, 0.95);
    self.centerYRatio = PRClampDouble(self.centerYRatio, 0.05, 0.95);
    if (self.centerTextMode < 0 || self.centerTextMode > 2) {
        self.centerTextMode = PRCenterTextModeTimeAndPhase;
    }
    if (!self.segments || self.segments.count == 0) {
        self.segments = [NSMutableArray arrayWithObject:
                         [PRSegment segmentWithName:@"Focus 1" colorHex:@"#4ECDC4" studyMinutes:25 breakMinutes:5 customWeight:0]];
    }
    for (PRSegment *seg in self.segments) {
        seg.studyMinutes = PRClampDouble(seg.studyMinutes, 0.5, 240.0);
        seg.breakMinutes = PRClampDouble(seg.breakMinutes, 0.0, 120.0);
        seg.customWeight = PRClampDouble(seg.customWeight, 0.0, 1000.0);
    }
    self.activePresetIndex = (self.activePresetIndex == 1) ? 1 : 0;
}

- (PRRingPreset *)snapshotPresetNamed:(NSString *)name {
    PRRingPreset *p = [[PRRingPreset alloc] init];
    p.name = name.length > 0 ? name : @"Preset";
    p.showStudyBreakSplit = self.showStudyBreakSplit;
    p.centerTextMode = self.centerTextMode;
    p.overallOpacity = self.overallOpacity;
    p.fillOpacity = self.fillOpacity;
    p.diameter = self.diameter;
    p.ringThickness = self.ringThickness;
    p.startAngleDeg = self.startAngleDeg;
    p.gapDegrees = self.gapDegrees;
    p.segments = [[NSMutableArray alloc] initWithArray:self.segments copyItems:YES];
    return p;
}

- (void)ensureTwoPresets {
    if (!self.presets) {
        self.presets = [NSMutableArray array];
    }
    if (self.presets.count == 0) {
        // Migrate existing customized ring directly into Preset 1
        [self.presets addObject:[self snapshotPresetNamed:@"Preset 1"]];
    }
    if (self.presets.count == 1) {
        [self.presets addObject:[PRRingPreset defaultSecondaryPreset]];
    }
    while (self.presets.count > 2) {
        [self.presets removeLastObject];
    }
    if (self.presets[0].name.length == 0) self.presets[0].name = @"Preset 1";
    if (self.presets[1].name.length == 0) self.presets[1].name = @"Preset 2";
    self.activePresetIndex = (self.activePresetIndex == 1) ? 1 : 0;
}

- (PRRingPreset *)activePreset {
    [self ensureTwoPresets];
    return self.presets[self.activePresetIndex];
}

- (void)captureActivePresetFromCurrentFields {
    [self normalize];
    [self ensureTwoPresets];
    NSString *existingName = self.presets[self.activePresetIndex].name;
    self.presets[self.activePresetIndex] = [self snapshotPresetNamed:existingName];
}

- (void)applyPresetAtIndex:(NSInteger)index {
    [self ensureTwoPresets];
    NSInteger target = (index == 1) ? 1 : 0;
    PRRingPreset *p = self.presets[target];
    self.activePresetIndex = target;
    self.showStudyBreakSplit = p.showStudyBreakSplit;
    self.centerTextMode = p.centerTextMode;
    self.overallOpacity = p.overallOpacity;
    self.fillOpacity = p.fillOpacity;
    self.diameter = p.diameter;
    self.ringThickness = p.ringThickness;
    self.startAngleDeg = p.startAngleDeg;
    self.gapDegrees = p.gapDegrees;
    self.segments = [[NSMutableArray alloc] initWithArray:p.segments copyItems:YES];
    [self normalize];
}

- (void)switchToPresetIndex:(NSInteger)index {
    [self ensureTwoPresets];
    NSInteger target = (index == 1) ? 1 : 0;
    if (target == self.activePresetIndex) return;
    [self captureActivePresetFromCurrentFields];
    [self applyPresetAtIndex:target];
}

- (void)copyActivePresetToOtherPreset {
    [self captureActivePresetFromCurrentFields];
    NSInteger otherIdx = (self.activePresetIndex == 0) ? 1 : 0;
    NSString *otherName = self.presets[otherIdx].name;
    PRRingPreset *dup = [self.presets[self.activePresetIndex] copy];
    dup.name = otherName.length > 0 ? otherName : (otherIdx == 0 ? @"Preset 1" : @"Preset 2");
    self.presets[otherIdx] = dup;
}

- (NSArray<NSNumber *> *)segmentFractions {
    [self normalize];
    double totalWeight = 0.0;
    for (PRSegment *seg in self.segments) {
        totalWeight += [seg effectiveWeight];
    }
    if (totalWeight <= 0.0) totalWeight = (double)self.segments.count;
    NSMutableArray<NSNumber *> *fracs = [NSMutableArray arrayWithCapacity:self.segments.count];
    for (PRSegment *seg in self.segments) {
        [fracs addObject:@([seg effectiveWeight] / totalWeight)];
    }
    return fracs;
}

- (double)totalStudyMinutes {
    double sum = 0.0;
    for (PRSegment *seg in self.segments) sum += seg.studyMinutes;
    return sum;
}

- (double)totalBreakMinutes {
    double sum = 0.0;
    for (PRSegment *seg in self.segments) sum += seg.breakMinutes;
    return sum;
}

- (id)copyWithZone:(NSZone *)zone {
    PRConfig *copy = [[PRConfig allocWithZone:zone] init];
    copy.enabled = self.enabled;
    copy.touchThrough = self.touchThrough;
    copy.loopCycle = self.loopCycle;
    copy.showStudyBreakSplit = self.showStudyBreakSplit;
    copy.soundEnabled = self.soundEnabled;
    copy.hapticEnabled = self.hapticEnabled;
    copy.homeHoldToggleEnabled = self.homeHoldToggleEnabled;
    copy.centerTextMode = self.centerTextMode;
    copy.overallOpacity = self.overallOpacity;
    copy.fillOpacity = self.fillOpacity;
    copy.diameter = self.diameter;
    copy.ringThickness = self.ringThickness;
    copy.startAngleDeg = self.startAngleDeg;
    copy.gapDegrees = self.gapDegrees;
    copy.centerXRatio = self.centerXRatio;
    copy.centerYRatio = self.centerYRatio;
    copy.segments = [[NSMutableArray alloc] initWithArray:self.segments copyItems:YES];
    copy.activePresetIndex = self.activePresetIndex;
    copy.presets = [[NSMutableArray alloc] initWithArray:self.presets copyItems:YES];
    return copy;
}

- (NSDictionary *)toDictionary {
    [self ensureTwoPresets];
    NSMutableArray *segs = [NSMutableArray arrayWithCapacity:self.segments.count];
    for (PRSegment *s in self.segments) {
        [segs addObject:[s toDictionary]];
    }
    NSMutableArray *presetDicts = [NSMutableArray arrayWithCapacity:self.presets.count];
    for (PRRingPreset *p in self.presets) {
        [presetDicts addObject:[p toDictionary]];
    }
    return @{
        @"enabled": @(self.enabled),
        @"touchThrough": @(self.touchThrough),
        @"loopCycle": @(self.loopCycle),
        @"showStudyBreakSplit": @(self.showStudyBreakSplit),
        @"soundEnabled": @(self.soundEnabled),
        @"hapticEnabled": @(self.hapticEnabled),
        @"homeHoldToggleEnabled": @(self.homeHoldToggleEnabled),
        @"centerTextMode": @(self.centerTextMode),
        @"overallOpacity": @(self.overallOpacity),
        @"fillOpacity": @(self.fillOpacity),
        @"diameter": @(self.diameter),
        @"ringThickness": @(self.ringThickness),
        @"startAngleDeg": @(self.startAngleDeg),
        @"gapDegrees": @(self.gapDegrees),
        @"centerXRatio": @(self.centerXRatio),
        @"centerYRatio": @(self.centerYRatio),
        @"segments": segs,
        @"activePresetIndex": @(self.activePresetIndex),
        @"presets": presetDicts,
    };
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    PRConfig *cfg = [PRConfig defaultConfig];
    if (![dict isKindOfClass:[NSDictionary class]]) return cfg;

    if (dict[@"enabled"]) cfg.enabled = [dict[@"enabled"] boolValue];
    if (dict[@"touchThrough"]) cfg.touchThrough = [dict[@"touchThrough"] boolValue];
    if (dict[@"loopCycle"]) cfg.loopCycle = [dict[@"loopCycle"] boolValue];
    if (dict[@"showStudyBreakSplit"]) cfg.showStudyBreakSplit = [dict[@"showStudyBreakSplit"] boolValue];
    if (dict[@"soundEnabled"]) cfg.soundEnabled = [dict[@"soundEnabled"] boolValue];
    if (dict[@"hapticEnabled"]) cfg.hapticEnabled = [dict[@"hapticEnabled"] boolValue];
    if (dict[@"homeHoldToggleEnabled"]) cfg.homeHoldToggleEnabled = [dict[@"homeHoldToggleEnabled"] boolValue];
    if (dict[@"centerTextMode"]) cfg.centerTextMode = (PRCenterTextMode)[dict[@"centerTextMode"] integerValue];

    if (dict[@"overallOpacity"]) cfg.overallOpacity = [dict[@"overallOpacity"] doubleValue];
    if (dict[@"fillOpacity"]) cfg.fillOpacity = [dict[@"fillOpacity"] doubleValue];
    if (dict[@"diameter"]) cfg.diameter = [dict[@"diameter"] doubleValue];
    if (dict[@"ringThickness"]) cfg.ringThickness = [dict[@"ringThickness"] doubleValue];
    if (dict[@"startAngleDeg"]) cfg.startAngleDeg = [dict[@"startAngleDeg"] doubleValue];
    if (dict[@"gapDegrees"]) cfg.gapDegrees = [dict[@"gapDegrees"] doubleValue];
    if (dict[@"centerXRatio"]) cfg.centerXRatio = [dict[@"centerXRatio"] doubleValue];
    if (dict[@"centerYRatio"]) cfg.centerYRatio = [dict[@"centerYRatio"] doubleValue];

    if ([dict[@"segments"] isKindOfClass:[NSArray class]]) {
        NSMutableArray<PRSegment *> *parsed = [NSMutableArray array];
        for (id item in dict[@"segments"]) {
            if ([item isKindOfClass:[NSDictionary class]]) {
                [parsed addObject:[PRSegment fromDictionary:(NSDictionary *)item]];
            }
        }
        if (parsed.count > 0) {
            cfg.segments = parsed;
        }
    }

    if (dict[@"activePresetIndex"]) {
        cfg.activePresetIndex = ([dict[@"activePresetIndex"] integerValue] == 1) ? 1 : 0;
    }

    cfg.presets = [NSMutableArray array];
    if ([dict[@"presets"] isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)dict[@"presets"];
        for (NSInteger i = 0; i < (NSInteger)arr.count && i < 2; i++) {
            id item = arr[i];
            NSString *fallback = (i == 0) ? @"Preset 1" : @"Preset 2";
            if ([item isKindOfClass:[NSDictionary class]]) {
                [cfg.presets addObject:[PRRingPreset fromDictionary:(NSDictionary *)item fallbackName:fallback]];
            }
        }
    }

    [cfg normalize];
    [cfg ensureTwoPresets];
    return cfg;
}

+ (instancetype)loadFromDisk {
    NSData *data = [NSData dataWithContentsOfFile:kPRPrefsPath];
    if (!data) {
        return [PRConfig defaultConfig];
    }
    NSError *err = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (err || ![json isKindOfClass:[NSDictionary class]]) {
        return [PRConfig defaultConfig];
    }
    return [PRConfig fromDictionary:(NSDictionary *)json];
}

- (BOOL)saveToDisk {
    [self normalize];
    [self ensureTwoPresets];
    [self captureActivePresetFromCurrentFields];
    NSString *dir = [kPRPrefsPath stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:[self toDictionary]
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:&err];
    if (err || !data) return NO;
    return [data writeToFile:kPRPrefsPath atomically:YES];
}

@end

static NSString *PRFormatStudyMinutes(double minutes) {
    if (!isfinite(minutes) || minutes <= 0.0) return @"";
    if (minutes >= 60.0) {
        NSInteger totalRounded = (NSInteger)llround(minutes);
        NSInteger hrs = totalRounded / 60;
        NSInteger remMins = totalRounded % 60;
        return (remMins > 0)
            ? [NSString stringWithFormat:@"%ldh %ldm", (long)hrs, (long)remMins]
            : [NSString stringWithFormat:@"%ldh", (long)hrs];
    }
    if (minutes >= 1.0) {
        return [NSString stringWithFormat:@"%ldm", (long)llround(minutes)];
    }
    return [NSString stringWithFormat:@"%.1fm", minutes];
}

static NSString *PRFormatSessionSummary(NSInteger count, double minutes) {
    NSString *dur = PRFormatStudyMinutes(minutes);
    if (count <= 0) {
        return dur.length > 0
            ? [NSString stringWithFormat:@"0 sessions · %@", dur]
            : @"0 sessions";
    }
    NSString *noun = (count == 1) ? @"session" : @"sessions";
    return dur.length > 0
        ? [NSString stringWithFormat:@"%ld %@ · %@", (long)count, noun, dur]
        : [NSString stringWithFormat:@"%ld %@", (long)count, noun];
}

@implementation PRDayStats

- (NSDictionary *)toDictionary {
    return @{
        @"date": self.dateString ?: @"",
        @"completedCount": @(MAX(0, self.completedCount)),
        @"totalStudyMinutes": @(isfinite(self.totalStudyMinutes) ? MAX(0.0, self.totalStudyMinutes) : 0.0),
    };
}

+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *date = [dict[@"date"] isKindOfClass:[NSString class]] ? dict[@"date"] : @"";
    if (date.length == 0) return nil;
    PRDayStats *day = [[PRDayStats alloc] init];
    day.dateString = date;
    day.completedCount = [dict[@"completedCount"] respondsToSelector:@selector(integerValue)]
        ? MAX(0, [dict[@"completedCount"] integerValue]) : 0;
    double mins = [dict[@"totalStudyMinutes"] respondsToSelector:@selector(doubleValue)]
        ? [dict[@"totalStudyMinutes"] doubleValue] : 0.0;
    day.totalStudyMinutes = isfinite(mins) ? MAX(0.0, mins) : 0.0;
    if (day.completedCount == 0 && day.totalStudyMinutes <= 0.0) {
        return nil;
    }
    return day;
}

- (NSString *)displayDateString {
    if (self.dateString.length == 0) return @"Past day";
    static NSDateFormatter *parser = nil;
    static NSDateFormatter *display = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        parser = [[NSDateFormatter alloc] init];
        parser.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        parser.dateFormat = @"yyyy-MM-dd";
        display = [[NSDateFormatter alloc] init];
        display.dateFormat = @"EEE, MMM d";
    });
    parser.timeZone = [NSTimeZone localTimeZone];
    display.timeZone = [NSTimeZone localTimeZone];
    NSDate *date = [parser dateFromString:self.dateString];
    if (!date) return self.dateString;
    if ([[NSCalendar currentCalendar] isDateInYesterday:date]) {
        return @"Yesterday";
    }
    return [display stringFromDate:date];
}

- (NSString *)formattedSummaryText {
    return PRFormatSessionSummary(self.completedCount, self.totalStudyMinutes);
}

@end

@implementation PRSessionStats

static const NSUInteger kPRMaxHistoryDays = 90;

+ (NSString *)todayDateString {
    NSDateComponents *comps = [[NSCalendar currentCalendar]
                               components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay)
                               fromDate:[NSDate date]];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld",
            (long)comps.year, (long)comps.month, (long)comps.day];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _dateString = [PRSessionStats todayDateString];
        _completedCount = 0;
        _totalStudyMinutes = 0.0;
        _history = [NSMutableArray array];
    }
    return self;
}

- (void)archiveDayWithDate:(NSString *)date count:(NSInteger)count minutes:(double)minutes {
    if (date.length == 0 || (count <= 0 && minutes <= 0.0)) return;
    if (!self.history) self.history = [NSMutableArray array];

    PRDayStats *existing = nil;
    for (PRDayStats *d in self.history) {
        if ([d.dateString isEqualToString:date]) {
            existing = d;
            break;
        }
    }
    if (existing) {
        existing.completedCount = MAX(0, existing.completedCount + count);
        existing.totalStudyMinutes = MAX(0.0, existing.totalStudyMinutes + minutes);
    } else {
        PRDayStats *day = [[PRDayStats alloc] init];
        day.dateString = date;
        day.completedCount = MAX(0, count);
        day.totalStudyMinutes = isfinite(minutes) ? MAX(0.0, minutes) : 0.0;
        [self.history addObject:day];
    }
    [self normalizeHistory];
}

- (void)normalizeHistory {
    if (!self.history) {
        self.history = [NSMutableArray array];
        return;
    }
    [self.history sortUsingComparator:^NSComparisonResult(PRDayStats *a, PRDayStats *b) {
        return [b.dateString compare:a.dateString];
    }];
    while (self.history.count > kPRMaxHistoryDays) {
        [self.history removeLastObject];
    }
}

+ (instancetype)loadToday {
    PRSessionStats *stats = [[PRSessionStats alloc] init];
    NSString *today = [self todayDateString];
    stats.dateString = today;
    stats.completedCount = 0;
    stats.totalStudyMinutes = 0.0;
    stats.history = [NSMutableArray array];

    NSData *data = [NSData dataWithContentsOfFile:kPRStatsPath];
    if (!data) return stats;

    NSError *err = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (err || ![json isKindOfClass:[NSDictionary class]]) return stats;

    NSDictionary *dict = (NSDictionary *)json;
    if ([dict[@"history"] isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)dict[@"history"]) {
            PRDayStats *day = [PRDayStats fromDictionary:item];
            if (day && ![day.dateString isEqualToString:today]) {
                [stats archiveDayWithDate:day.dateString count:day.completedCount minutes:day.totalStudyMinutes];
            } else if (day && [day.dateString isEqualToString:today]) {
                stats.completedCount += day.completedCount;
                stats.totalStudyMinutes += day.totalStudyMinutes;
            }
        }
    }

    NSString *storedDate = [dict[@"date"] isKindOfClass:[NSString class]] ? dict[@"date"] : @"";
    NSInteger storedCount = [dict[@"completedCount"] respondsToSelector:@selector(integerValue)]
        ? MAX(0, [dict[@"completedCount"] integerValue]) : 0;
    double storedMins = [dict[@"totalStudyMinutes"] respondsToSelector:@selector(doubleValue)]
        ? [dict[@"totalStudyMinutes"] doubleValue] : 0.0;
    if (!isfinite(storedMins) || storedMins < 0.0) storedMins = 0.0;

    if ([storedDate isEqualToString:today]) {
        stats.completedCount = storedCount;
        stats.totalStudyMinutes = storedMins;
    } else if (storedDate.length > 0 && (storedCount > 0 || storedMins > 0.0)) {
        // Archive previous day instead of dropping it on upgrade/day rollover
        [stats archiveDayWithDate:storedDate count:storedCount minutes:storedMins];
        [stats saveToDisk];
    }
    [stats normalizeHistory];
    return stats;
}

- (void)refreshForTodayIfNeeded {
    NSString *today = [PRSessionStats todayDateString];
    if (![self.dateString isEqualToString:today]) {
        [self archiveDayWithDate:self.dateString count:self.completedCount minutes:self.totalStudyMinutes];
        self.dateString = today;
        self.completedCount = 0;
        self.totalStudyMinutes = 0.0;
        [self saveToDisk];
    }
}

- (void)recordCompletedStudyMinutes:(double)minutes {
    [self refreshForTodayIfNeeded];
    self.completedCount += 1;
    if (isfinite(minutes) && minutes > 0.0) {
        self.totalStudyMinutes += minutes;
    }
    [self saveToDisk];
}

- (void)recordPartialStudyMinutes:(double)minutes {
    if (!isfinite(minutes) || minutes <= 0.0) return;
    [self refreshForTodayIfNeeded];
    self.totalStudyMinutes += minutes;
    [self saveToDisk];
}

- (BOOL)saveToDisk {
    NSString *dir = [kPRStatsPath stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    [self normalizeHistory];
    NSMutableArray *histArr = [NSMutableArray arrayWithCapacity:self.history.count];
    for (PRDayStats *day in self.history) {
        [histArr addObject:[day toDictionary]];
    }
    NSDictionary *dict = @{
        @"date": self.dateString ?: [PRSessionStats todayDateString],
        @"completedCount": @(self.completedCount),
        @"totalStudyMinutes": @(self.totalStudyMinutes),
        @"history": histArr,
    };
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:&err];
    if (err || !data) return NO;
    return [data writeToFile:kPRStatsPath atomically:YES];
}

- (NSString *)formattedBadgeText {
    [self refreshForTodayIfNeeded];
    return [NSString stringWithFormat:@"Today: %@",
            PRFormatSessionSummary(self.completedCount, self.totalStudyMinutes)];
}

@end
