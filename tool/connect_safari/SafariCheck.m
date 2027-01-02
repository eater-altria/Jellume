// Only the test runner sees this IPC channel. Safari receives the QR via a
// separate one-shot HTTP redirect and uses its own networking throughout.
#import <XCTest/XCTest.h>
#import <arpa/inet.h>
#import <sys/socket.h>
#import <unistd.h>

#if !TARGET_OS_SIMULATOR || !TARGET_OS_IOS
#error Requires the dedicated iOS simulator
#endif

@interface SafariCheck : XCTestCase
@end

@implementation SafariCheck {
    FILE *_control;
    XCUIApplication *_safari;
}

- (void)report:(NSString *)message {
    XCTAssertGreaterThan(fprintf(_control, "%s\n", message.UTF8String), 0);
    XCTAssertEqual(fflush(_control), 0);
}

- (void)expectSignal:(const char *)message {
    char line[32] = {0};
    XCTAssertTrue(fgets(line, sizeof(line), _control) && strcmp(line, message) == 0);
}

- (void)tearDown {
    if (_safari) [_safari terminate];
    if (_control) fclose(_control);
    [super tearDown];
}

- (void)testOneTimeSearch {
    self.continueAfterFailure = NO;
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    XCTAssertTrue([env[@"SIMULATOR_UDID"] isEqualToString:env[@"CHECK_PHONE"]]);
    int controlPort = [env[@"CHECK_CONTROL"] intValue];
    XCTAssertTrue(controlPort > 1024 && controlPort <= 65535);
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    XCTAssertGreaterThanOrEqual(fd, 0);
    struct sockaddr_in local = {
        .sin_len = sizeof(local), .sin_family = AF_INET, .sin_port = htons(controlPort),
        .sin_addr = { .s_addr = htonl(INADDR_LOOPBACK) },
    };
    struct timeval timeout = { .tv_sec = 60 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    XCTAssertEqual(connect(fd, (struct sockaddr *)&local, sizeof(local)), 0);
    _control = fdopen(fd, "r+");
    XCTAssertTrue(_control != NULL);
    setvbuf(_control, NULL, _IONBF, 0);
    [self report:@"ready"];
    [self expectSignal:"open\n"];
    _safari = [[XCUIApplication alloc] initWithBundleIdentifier:@"com.apple.mobilesafari"];
    XCTAssertTrue([_safari waitForState:XCUIApplicationStateRunningForeground timeout:20]);
    [self report:@"opened"];

    XCUIElementQuery *web = _safari.webViews;
    NSPredicate *digits = [NSPredicate predicateWithFormat:@"label MATCHES %@", @"[0-9]{6}"];
    XCUIElement *code = [web.staticTexts matchingPredicate:digits].firstMatch;
    if (![code waitForExistenceWithTimeout:20]) {
        [self report:_safari.alerts.count ? @"alert" : web.count ? @"no-code" : @"no-page"];
        XCTFail(@"No pairing prompt");
        return;
    }
    // No code literals in predicates, assertions, attachments or diagnostic messages.
    [self report:code.label];
    [self expectSignal:"approved\n"];
    XCUIElement *field = web.textFields.firstMatch;
    XCTAssertTrue([field waitForExistenceWithTimeout:15]);
    [field tap];
    [self report:@"focused"];
    [self expectSignal:"commit\n"];
    [field typeText:@"星际"];
    XCTAssertTrue([field.value isEqual:@"星际"]);
    [self report:@"typed"];
    [self expectSignal:"submit\n"];
    if (!field.exists || ![field.value isEqual:@"星际"]) {
        [self report:@"draft-lost"];
        XCTFail(@"The committed search draft changed");
        return;
    }
    // Select exactly one input path before the test. Do not follow an
    // ineffective tap with a Return key, or send a second command.
    if ([env[@"CHECK_SUBMIT"] isEqualToString:@"return"]) {
        [self report:@"return"];
        NSPredicate *action = [NSPredicate predicateWithFormat:
            @"label IN[c] %@", @[@"搜索", @"搜尋", @"Search", @"検索", @"Return", @"Go", @"前往", @"换行"]];
        XCUIElement *key = [[_safari.keyboards descendantsMatchingType:XCUIElementTypeAny]
                            matchingPredicate:action].firstMatch;
        // A synthetic hardware Return can be consumed by a software IME
        // without generating any input event on the page. Use the visible
        // action key, or type one newline when the keyboard is external.
        if (key.exists && key.hittable) [key tap];
        else [field typeText:@"\n"];
    } else {
        XCTAssertTrue([env[@"CHECK_SUBMIT"] isEqualToString:@"button"]);
        NSPredicate *search = [NSPredicate predicateWithFormat:@"label IN %@", @[@"搜索", @"搜尋", @"Search", @"検索"]];
        XCUIElement *submit = [web.buttons matchingPredicate:search].firstMatch;
        if (!submit.exists || !submit.enabled || !submit.hittable) {
            [self report:@"button-unavailable"];
            XCTFail(@"Web search button is not tappable");
            return;
        }
        [self report:@"button"];
        [submit tap];
    }
    [self report:@"action-sent"];
    if (![field waitForNonExistenceWithTimeout:10]) {
        [self report:_safari.keyboards.count ? @"open-keyboard" : @"open-no-keyboard"];
        // Keep Safari alive until the host has reported its own outcome.
        [self expectSignal:"finish\n"];
        XCTFail(@"The web input stayed open after submission");
        return;
    }
    [self report:@"closed"];
    NSPredicate *ended = [NSPredicate predicateWithFormat:@"label IN %@",
        @[@"已断开连接", @"已中斷連線", @"Disconnected", @"切断されました"]];
    XCUIElement *disconnected = [[web descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:ended].firstMatch;
    if (![disconnected waitForExistenceWithTimeout:10] || field.exists) {
        [self report:field.exists ? @"reopened" : @"no-disconnect"];
        [self expectSignal:"finish\n"];
        XCTFail(@"No browser acknowledgement of the one-shot release");
        return;
    }
    [self report:@"released"];
    [self expectSignal:"finish\n"];
    [_safari typeKey:@"w" modifierFlags:XCUIKeyModifierCommand];
}
@end
