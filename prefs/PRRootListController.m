#import "PRRootListController.h"
#import <Preferences/PSSpecifier.h>
#import <notify.h>

static NSString * const kPRPrefsJsonPath = @"/var/mobile/Library/Preferences/com.codmd.pomodororing.json";

@implementation PRRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (NSMutableDictionary *)loadConfigDict {
    NSData *data = [NSData dataWithContentsOfFile:kPRPrefsJsonPath];
    if (!data) return [NSMutableDictionary dictionary];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    return [obj isKindOfClass:[NSMutableDictionary class]] ? obj : [NSMutableDictionary dictionary];
}

- (void)saveConfigDict:(NSDictionary *)dict {
    NSString *dir = [kPRPrefsJsonPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:nil];
    if (data) {
        [data writeToFile:kPRPrefsJsonPath atomically:YES];
    }
    notify_post("com.codmd.pomodororing/reload");
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return [specifier propertyForKey:@"default"];
    NSDictionary *cfg = [self loadConfigDict];
    id val = cfg[key];
    return val ?: [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key || !value) return;
    NSMutableDictionary *cfg = [self loadConfigDict];
    cfg[key] = value;
    [self saveConfigDict:cfg];
}

- (void)openLiveEditor {
    NSMutableDictionary *cfg = [self loadConfigDict];
    cfg[@"enabled"] = @YES;
    [self saveConfigDict:cfg];
    notify_post("com.codmd.pomodororing/open-editor");
}

- (void)resetCirclePosition {
    notify_post("com.codmd.pomodororing/reset-position");
}

@end
