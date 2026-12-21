#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CQDecryptSourceFormat) {
    CQDecryptSourceFormatUnknown = 0,
    CQDecryptSourceFormatCQ = 1,
    CQDecryptSourceFormatForeign = 2, // 兼容格式普通加密
};

typedef NS_ENUM(NSInteger, CQDecryptContentKind) {
    CQDecryptContentKindUnknown = 0,
    CQDecryptContentKindText = 1,
    CQDecryptContentKindImage = 2,
    CQDecryptContentKindVideo = 3,
    CQDecryptContentKindFile = 4,
};

@interface CQDecryptResult : NSObject
@property (nonatomic, assign) CQDecryptSourceFormat format;
@property (nonatomic, assign) CQDecryptContentKind kind;
@property (nonatomic, copy, nullable) NSString *text;
@property (nonatomic, strong, nullable) NSData *data;
@property (nonatomic, assign) unsigned long long fileSize;
@property (nonatomic, copy, nullable) NSString *suggestedFileName;
@property (nonatomic, copy, nullable) NSString *tempFilePath;
@property (nonatomic, copy, nullable) NSString *sourcePath;
@end

/// 快速判断一段文本是否可能是 WCRefine 手机版的普通加密文字（用于右键菜单按需显示「解密」）。
BOOL CQMessageDecryptLooksLikeEncryptedText(NSString * _Nullable text);

/// 判断一条 type=49 的消息是否为文件消息（排除引用回复中的 <refermsg><type>6</type>）。
BOOL CQMessageDecryptIsFileAppMsg(uint32_t messageType,
                                   uint32_t messageSubtype,
                                   NSString * _Nullable body);

/// 尝试解密普通加密文字（兼容 WCRefine 手机版普通加密格式）。
/// 若为指定用户或密码加密，返回 nil 并在 error 中给出明确说明。
CQDecryptResult * _Nullable CQMessageDecryptText(NSString * _Nullable text,
                                                   NSError * _Nullable * _Nullable error);

/// 尝试解密普通加密文件（支持 WCRefine 手机版普通加密的文字/图片/视频/文件）。
CQDecryptResult * _Nullable CQMessageDecryptFileAtPath(NSString * _Nullable path,
                                                         NSError * _Nullable * _Nullable error);

/// 处理聊天右键菜单点击「解密」：按消息类型解密文字或定位本地文件并弹窗预览。
void CQMessageDecryptHandleChatMessage(uint32_t messageType,
                                        uint32_t messageSubtype,
                                        NSString * _Nullable body,
                                        NSArray<NSString *> * _Nullable candidateStrings);

/// 从菜单栏打开文件选择面板，解密本地 WCRefine 手机版普通加密文件并预览。
void CQMessageDecryptPresentOpenFilePanel(void);

/// 解密剪贴板中的 WCRefine 手机版普通加密文字并预览。
void CQMessageDecryptPresentClipboardText(void);

NS_ASSUME_NONNULL_END
