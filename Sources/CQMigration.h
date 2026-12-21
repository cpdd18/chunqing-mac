#pragma once

#import <Foundation/Foundation.h>

/// 项目以前叫 WCRefine。这里是唯一还认识旧名字的地方：旧设置搬到新名字下，旧配置文件仍能导入。
extern NSString *const kCQLegacyName;

/// 旧设置键对应的新键。不是旧键时原样返回。
NSString *CQMigratedKey(NSString *key);

/// 把字典里的旧键换成新键，新键已有值时以新键为准。按账号保存的设置会一起换。
NSDictionary *CQMigratedPreferences(NSDictionary *preferences);

/// 把旧设置搬到新键下并删掉旧键。没有旧键时什么也不做。
void CQMigrateDefaults(NSUserDefaults *defaults);

/// 把旧的数据目录改成新名字。新目录已经存在时不动旧目录。
void CQMigrateSupportDirectory(void);
