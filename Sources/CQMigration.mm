#import "CQMigration.h"

NSString *const kCQLegacyName = @"WCRefine";

NSString *CQMigratedKey(NSString *key) {
    if ([key hasPrefix:@"WCRefineMac"]) return [@"Chunqing" stringByAppendingString:[key substringFromIndex:11]];
    if ([key hasPrefix:@"WCRAccountProfile"] || [key hasPrefix:@"WCRReceive"]) {
        return [@"CQ" stringByAppendingString:[key substringFromIndex:3]];
    }
    return key;
}

NSDictionary *CQMigratedPreferences(NSDictionary *preferences) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [preferences enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        (void)stop;
        NSString *migrated = [key isKindOfClass:NSString.class] ? CQMigratedKey(key) : key;
        if (![migrated isEqual:key] && preferences[migrated]) return;
        if ([migrated isEqual:@"CQAccountProfiles"] && [value isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *accounts = [NSMutableDictionary dictionary];
            for (id account in value) {
                id stored = value[account];
                accounts[account] = [stored isKindOfClass:NSDictionary.class] ? CQMigratedPreferences(stored) : stored;
            }
            value = accounts;
        }
        result[migrated] = value;
    }];
    return result;
}

void CQMigrateDefaults(NSUserDefaults *defaults) {
    NSDictionary *all = defaults.dictionaryRepresentation;
    NSMutableDictionary *old = [NSMutableDictionary dictionary];
    for (NSString *key in all) {
        if (![CQMigratedKey(key) isEqualToString:key]) old[key] = all[key];
    }
    [CQMigratedPreferences(old) enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        (void)stop;
        if (![defaults objectForKey:key]) [defaults setObject:value forKey:key];
    }];
    for (NSString *key in old) [defaults removeObjectForKey:key];
}

void CQMigrateSupportDirectory(void) {
    NSString *support = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    NSString *old = [support stringByAppendingPathComponent:kCQLegacyName];
    NSString *current = [support stringByAppendingPathComponent:@"Chunqing"];
    NSFileManager *files = NSFileManager.defaultManager;
    if (![files fileExistsAtPath:old] || [files fileExistsAtPath:current]) return;
    [files moveItemAtPath:old toPath:current error:nil];
}
