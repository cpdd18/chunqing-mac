// Offline only.
#import "../Sources/CQRules.h"
#import "../Sources/CQPayAlert.h"
#undef NDEBUG
#include <cassert>
#include <cstdio>

static CQIncomingMessage *Message(NSString *session, NSString *text) {
    CQIncomingMessage *message = [CQIncomingMessage new];
    message.session = session;
    message.sender = session;
    message.text = text;
    message.group = [session hasSuffix:@"@chatroom"];
    return message;
}

int main() {
    @autoreleasepool {
        // 到账提醒：红包看 receivehongbao；转账只认待收款且收款人是自己；群收款 AA 不算。
        const std::string packet = "wxid_a:\n<msg><appmsg><wcpayinfo><nativeurl>wxpay://c2cbizmessagehandler/hongbao/receivehongbao?x=1</nativeurl>"
                                   "<sendertitle><![CDATA[恭喜发财，大吉大利]]></sendertitle></wcpayinfo></appmsg></msg>";
        assert(CQPayAlertClassify(packet, "") == CQPayAlertKindRedPacket);
        assert(CQPayAlertField(packet, "sendertitle") == "恭喜发财，大吉大利");
        const std::string transfer = "<msg><appmsg><wcpayinfo><paysubtype>1</paysubtype><feedesc><![CDATA[￥12.00]]></feedesc>"
                                     "<transferid>1000050001</transferid><receiver_username><![CDATA[wxid_me]]></receiver_username>"
                                     "<payer_username><![CDATA[wxid_friend]]></payer_username></wcpayinfo></appmsg></msg>";
        assert(CQPayAlertClassify(transfer, "wxid_me") == CQPayAlertKindTransfer);
        assert(CQPayAlertClassify(transfer, "wxid_friend") == CQPayAlertKindNone);
        assert(CQPayAlertClassify(transfer, "") == CQPayAlertKindNone);
        std::string received = transfer;
        received.replace(received.find("<paysubtype>1"), 13, "<paysubtype>3");
        assert(CQPayAlertClassify(received, "wxid_me") == CQPayAlertKindNone);
        assert(CQPayAlertClassify("<msg><appmsg><wcpayinfo><newaa/><transferid>1</transferid></wcpayinfo></appmsg></msg>",
                                  "wxid_me") == CQPayAlertKindNone);
        assert(CQPayAlertClassify("hello", "wxid_me") == CQPayAlertKindNone);
        assert(CQPayAlertField("<a>1</a>", "b").empty());
        assert([CQPayAlertBody(CQPayAlertKindRedPacket, @"群 · 甲", @"恭喜发财", nil)
                   isEqualToString:@"收到红包「恭喜发财」，来自 群 · 甲"]);
        assert([CQPayAlertBody(CQPayAlertKindTransfer, @"乙", @"", @"￥12.00")
                   isEqualToString:@"收到转账 ￥12.00，来自 乙"]);

        assert([CQRuleList(@" a, b\n\na；c ") isEqual:(@[@"a", @"b", @"c"])]);
        assert(CQRuleInWindow(@"22:00", @"07:00", 23 * 60) && CQRuleInWindow(@"22:00", @"07:00", 0));
        assert(!CQRuleInWindow(@"22:00", @"07:00", 7 * 60) && !CQRuleInWindow(@"", @"", 5));
        assert(!CQRuleHasWindow(@"24:00", @"07:00") && !CQRuleHasWindow(@"a:b", @"07:00"));

        NSDictionary *hello = @{@"match": @"contains", @"keywords": @"在吗,你好", @"replies": @"稍后回复"};
        NSArray *rules = @[hello];
        assert(CQAutoReplyMatch(rules, nil, Message(@"wxid_a", @"你好呀"), 0) == hello);
        assert(!CQAutoReplyMatch(rules, nil, Message(@"wxid_a", @"早"), 0));
        assert(!CQAutoReplyMatch(rules, @[@"wxid_a"], Message(@"wxid_a", @"你好"), 0));

        auto with = [&](NSDictionary *extra) {
            NSMutableDictionary *rule = [hello mutableCopy];
            [rule addEntriesFromDictionary:extra];
            return @[rule];
        };
        CQIncomingMessage *group = Message(@"1@chatroom", @"你好");
        assert(CQAutoReplyMatch(rules, nil, group, 0));
        assert(!CQAutoReplyMatch(with(@{@"group": @NO}), nil, group, 0));
        assert(!CQAutoReplyMatch(with(@{@"enabled": @NO}), nil, group, 0));
        assert(!CQAutoReplyMatch(with(@{@"sessions": @"2@chatroom"}), nil, group, 0));
        assert(!CQAutoReplyMatch(with(@{@"exclude": @"你"}), nil, group, 0));
        assert(!CQAutoReplyMatch(with(@{@"start": @"09:00", @"end": @"10:00"}), nil, group, 0));
        assert(!CQAutoReplyMatch(with(@{@"trigger": @"mention"}), nil, group, 0));
        group.mentionsMe = YES;
        assert(CQAutoReplyMatch(with(@{@"trigger": @"mention"}), nil, group, 0));
        group.pat = YES;
        assert(!CQAutoReplyMatch(rules, nil, group, 0));
        assert(CQAutoReplyMatch(with(@{@"trigger": @"pat", @"keywords": @""}), nil, group, 0));

        NSArray *regex = with(@{@"match": @"regex", @"keywords": @"^\\d{2,3}$"});
        assert(CQAutoReplyMatch(regex, nil, Message(@"wxid_a", @"123"), 0));
        assert(!CQAutoReplyMatch(regex, nil, Message(@"wxid_a", @"1234"), 0));
        assert(CQAutoReplyProblem(with(@{@"match": @"regex", @"keywords": @"("})[0]));
        assert(!CQAutoReplyMatch(with(@{@"match": @"exact"}), nil, Message(@"wxid_a", @"你好呀"), 0));
        assert(!CQAutoReplyMatch(with(@{@"match": @"prefix"}), nil, Message(@"wxid_a", @"嗨你好"), 0));
        assert(CQAutoReplyMatch(with(@{@"match": @"any", @"keywords": @""}), nil, Message(@"wxid_a", @""), 0));
        assert(CQAutoReplyProblem(with(@{@"replies": @" \n"})[0]));
        assert(CQAutoReplyProblem(with(@{@"keywords": @""})[0]));
        assert(CQAutoReplyProblem(with(@{@"start": @"09:00"})[0]));

        assert(!CQAutoReplyMatch(with(@{@"need": @"all"}), nil, Message(@"wxid_a", @"你好"), 0));
        assert(CQAutoReplyMatch(with(@{@"need": @"all"}), nil, Message(@"wxid_a", @"你好，在吗"), 0));
        CQIncomingMessage *everyone = Message(@"1@chatroom", @"@所有人 你好");
        assert(!CQAutoReplyMatch(with(@{@"trigger": @"mentionAll"}), nil, everyone, 0));
        everyone.mentionsAll = YES;
        assert(CQAutoReplyMatch(with(@{@"trigger": @"mentionAll"}), nil, everyone, 0));
        const int64_t human = CQAutoReplyDelay(@{@"delayMode": @"human"}, @"12345");
        assert(human >= 2100 && human < 3150);
        assert(CQAutoReplyDelay(@{@"delayMin": @"500"}, @"") == 500 && CQAutoReplyDelay(@{}, @"") == 0);
        assert(CQAutoReplyFavoriteIndex(@"{转发夹1}") == 0 && CQAutoReplyFavoriteIndex(@" {转发夹20}\n") == 19);
        assert(CQAutoReplyFavoriteIndex(@"{转发夹0}") == -1 && CQAutoReplyFavoriteIndex(@"{转发夹21}") == -1);
        assert(CQAutoReplyFavoriteIndex(@"看 {转发夹1}") == -1 && CQAutoReplyFavoriteIndex(@"{转发夹}") == -1);
        assert(CQAutoReplyFavoriteIndex(@"{转发夹1a}") == -1 && CQAutoReplyFavoriteIndex(@"{转发夹-1}") == -1);

        NSDictionary *only = @{@"titleOnly": @"测试", @"titleExclude": @"勿领"};
        assert(CQReceiveRulesAllow(only, @"a", @"测试红包", 0) && !CQReceiveRulesAllow(only, @"a", @"恭喜", 0));
        assert(!CQReceiveRulesAllow(only, @"a", @"测试勿领", 0));
        assert(!CQReceiveRulesAllow(@{@"titleOnly": @"^\\d+$", @"titleMatch": @"regex"}, @"a", @"a1", 0));
        NSDictionary *pause = @{@"sessionPauses": @"a=23:00-07:00"};
        assert(!CQReceiveRulesAllow(pause, @"a", @"", 0) && CQReceiveRulesAllow(pause, @"b", @"", 0));
        assert(CQReceiveRulesAllow(pause, @"a", @"", 12 * 60));

        assert([CQRuleRender(@"{name}：{content}{x}", @{@"name": @"{content}", @"content": @"1"})
                isEqualToString:@"{content}：1{x}"]);

        NSDictionary *receive = @{@"mode": @2, @"sessions": @"wxid_b", @"titleExclude": @"测试",
                                  @"pauseStart": @"00:00", @"pauseEnd": @"06:00",
                                  @"sessionDelays": @"wxid_a=1500\nwxid_c=999999"};
        assert(CQReceiveRulesAllow(receive, @"wxid_a", @"恭喜发财", 600));
        assert(!CQReceiveRulesAllow(receive, @"wxid_b", @"恭喜发财", 600));
        assert(!CQReceiveRulesAllow(receive, @"wxid_a", @"测试红包", 600));
        assert(!CQReceiveRulesAllow(receive, @"wxid_a", @"恭喜发财", 60));
        assert(CQReceiveRulesAllow(nil, @"wxid_a", nil, 60));
        assert(CQReceiveRulesDelay(receive, @"wxid_a", 300) == 1500);
        assert(CQReceiveRulesDelay(receive, @"wxid_c", 300) == 20000);
        assert(CQReceiveRulesDelay(receive, @"wxid_d", 300) == 300);
        for (int i = 0; i < 200; ++i) {
            const int64_t delay = CQReceiveRulesDelay(@{@"randomDelay": @100}, @"x", 300);
            assert(delay >= 300 && delay <= 400);
        }

        NSDictionary *recall = @{@"mode": @1, @"sessions": @"wxid_a,1@chatroom", @"group": @NO};
        assert(CQRecallRulesAllow(recall, @"wxid_a") && !CQRecallRulesAllow(recall, @"1@chatroom"));
        assert(!CQRecallRulesAllow(recall, @"wxid_b") && CQRecallRulesAllow(nil, @"1@openim"));
        puts("test-rules: ok");
    }
}
