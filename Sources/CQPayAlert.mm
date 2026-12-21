#import "CQPayAlert.h"

namespace {

constexpr size_t kMaxFieldBytes = 1024;

}  // namespace

std::string CQPayAlertField(std::string_view xml, std::string_view tag) {
    const std::string open = "<" + std::string(tag) + ">";
    const std::string close = "</" + std::string(tag) + ">";
    const size_t start = xml.find(open);
    if (start == std::string_view::npos) return {};
    const size_t begin = start + open.size();
    const size_t end = xml.find(close, begin);
    if (end == std::string_view::npos || end - begin > kMaxFieldBytes) return {};
    std::string_view value = xml.substr(begin, end - begin);
    constexpr std::string_view kOpen = "<![CDATA[";
    constexpr std::string_view kClose = "]]>";
    if (value.size() >= kOpen.size() + kClose.size() && value.substr(0, kOpen.size()) == kOpen &&
        value.substr(value.size() - kClose.size()) == kClose) {
        value = value.substr(kOpen.size(), value.size() - kOpen.size() - kClose.size());
    }
    return std::string(value);
}

CQPayAlertKind CQPayAlertClassify(std::string_view content, std::string_view account) {
    if (content.find("<wcpayinfo") == std::string_view::npos) return CQPayAlertKindNone;
    if (content.find("receivehongbao") != std::string_view::npos) return CQPayAlertKindRedPacket;
    if (account.empty() || content.find("<transferid") == std::string_view::npos) return CQPayAlertKindNone;
    if (content.find("<newaa") != std::string_view::npos) return CQPayAlertKindNone;
    if (CQPayAlertField(content, "paysubtype") != "1") return CQPayAlertKindNone;
    if (CQPayAlertField(content, "receiver_username") != account) return CQPayAlertKindNone;
    return CQPayAlertKindTransfer;
}

NSString *CQPayAlertBody(CQPayAlertKind kind, NSString *from, NSString *title, NSString *amount) {
    NSMutableString *body = [NSMutableString stringWithString:
        kind == CQPayAlertKindTransfer ? @"收到转账" : @"收到红包"];
    if (amount.length) [body appendFormat:@" %@", amount];
    if (title.length) [body appendFormat:@"「%@」", title];
    if (from.length) [body appendFormat:@"，来自 %@", from];
    return body;
}
