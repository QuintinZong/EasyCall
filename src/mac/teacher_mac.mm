// EasyCall 教师端(macOS 版) —— AppKit 界面层
// 功能与 Windows 端 EasyCall-Teacher.exe 对齐: 导入 Excel/CSV 名单、手动添加、勾选叫号、清屏、黑屏、
// 通知大屏、对话、局域网扫描/直连、服务器中转(含测试连接)、叫号历史、菜单栏图标、在线更新。
#import <Cocoa/Cocoa.h>

#include <curl/curl.h>
#include <spawn.h>
#include <unistd.h>

#include <memory>
#include <string>
#include <vector>

#include "../ec_xlsx.h"
#include "ec_core.h"

#ifndef EC_VERSION_STR
#error "EC_VERSION_STR 未定义: 请用 CMake 构建(scripts/build_mac.sh 从 src/ec_update.h 读取版本号)"
#endif
#ifndef EC_MAC_ARCH
#define EC_MAC_ARCH "arm64"
#endif

extern char** environ;

static NSString* const kUpdateAsset = @"EasyCall-Teacher-macOS-" EC_MAC_ARCH ".zip";
static NSString* const kUpdateSums = @"SHA256SUMS-macOS.txt";
static NSString* const kExeName = @"EasyCall-Teacher";

// ================== 字符串 / 配置 ==================

static NSString* NS(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()] ?: @""; }
static std::string U8(NSString* s) { return s ? std::string(s.UTF8String) : std::string(); }
static std::string TrimU8(NSString* s) { return ec::Trim(U8(s)); }
static std::string JStr(id v) { return [v isKindOfClass:[NSString class]] ? U8((NSString*)v) : std::string(); }

// ec_xlsx 使用 std::wstring; macOS 上 wchar_t 为 32 位(UTF-32)
static std::wstring ToW(NSString* s) {
    NSData* d = [s dataUsingEncoding:NSUTF32LittleEndianStringEncoding];
    return std::wstring((const wchar_t*)d.bytes, d.length / sizeof(wchar_t));
}
static std::string FromW(const std::wstring& w) {
    NSString* s = [[NSString alloc] initWithBytes:w.data()
                                           length:w.size() * sizeof(wchar_t)
                                         encoding:NSUTF32LittleEndianStringEncoding];
    return U8(s);
}

static NSUserDefaults* Defs() { return [NSUserDefaults standardUserDefaults]; }
static std::string CfgStr(NSString* key, const char* def) {
    NSString* v = [Defs() stringForKey:key];
    return v ? U8(v) : std::string(def);
}
static void CfgSet(NSString* key, const std::string& v) { [Defs() setObject:NS(v) forKey:key]; }

static ec::UpdateSettings LoadUpdateSettings() {
    ec::UpdateSettings u;
    u.mirrors = CfgStr(@"update.mirrors", u.mirrors.c_str());
    u.versionUrl = CfgStr(@"update.version_url", u.versionUrl.c_str());
    u.downloadBase = CfgStr(@"update.download_base", "");
    return u;
}

// 学生名单: ~/Library/Application Support/EasyCall/students.json, 格式与 Windows 版相同
static NSString* DataDir() {
    NSString* d = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
        stringByAppendingPathComponent:@"EasyCall"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static NSString* StudentsFile() { return [DataDir() stringByAppendingPathComponent:@"students.json"]; }

// ================== 小工具 ==================

static NSString* BundlePath() { return [[NSBundle mainBundle] bundlePath]; }
static bool IsTranslocated() { return [BundlePath() containsString:@"/AppTranslocation/"]; }

// 在后台启动 /bin/sh 脚本, 本进程退出后它会继续执行
static bool SpawnDetachedShell(NSString* script, NSArray<NSString*>* args) {
    std::vector<std::string> store = { "/bin/sh", "-c", U8(script), "easycall-helper" };
    for (NSString* a in args) store.push_back(U8(a));
    std::vector<char*> argv;
    for (auto& s : store) argv.push_back(&s[0]);
    argv.push_back(nullptr);
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
    posix_spawnattr_setpgroup(&attr, 0);
    pid_t pid = 0;
    int rc = posix_spawn(&pid, "/bin/sh", nullptr, &attr, argv.data(), environ);
    posix_spawnattr_destroy(&attr);
    return rc == 0;
}

static void RelaunchSelf() {
    NSString* sh = @"while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"";
    SpawnDetachedShell(sh, @[ [NSString stringWithFormat:@"%d", getpid()], BundlePath() ]);
    [NSApp terminate:nil];
}

static void Alert(NSString* title, NSString* msg, NSAlertStyle style) {
    NSAlert* a = [[NSAlert alloc] init];
    a.messageText = title;
    a.informativeText = msg ?: @"";
    a.alertStyle = style;
    [a runModal];
}

static NSTextField* Label(NSString* s, NSRect r) {
    NSTextField* l = [NSTextField labelWithString:s];
    l.frame = r;
    return l;
}

// 左上角为原点的容器, 坐标与 Windows 版布局一致
@interface FlipView : NSView
@end
@implementation FlipView
- (BOOL)isFlipped { return YES; }
@end

// ================== 应用 ==================

@interface AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource,
                                   NSTableViewDelegate, NSTextFieldDelegate, NSComboBoxDelegate>
@end

@implementation AppDelegate {
    NSWindow* _win;
    FlipView* _root;
    NSMutableDictionary<NSString*, NSView*>* _ctl;   // 布局用: 名称 -> 控件
    NSTableView* _table;
    NSTableView* _histTable;
    NSButton *_rbLan, *_rbRelay, *_ckCls;
    NSComboBox* _comboBoard;
    NSTextField *_edBase, *_edRoom, *_edPlace, *_status;
    NSStatusItem* _statusItem;
    NSTimer *_tStatus, *_tPing;
    dispatch_queue_t _q;   // 网络操作串行队列(发送/扫描/测试), 避免卡住界面

    std::vector<ec::Student> _students;
    std::vector<bool> _checked;
    NSMutableArray<NSString*>* _history;
    std::string _teacher;
    std::shared_ptr<ec::TeacherNet> _net;
    long _presence;
    bool _lanUp;

    // 对话
    NSWindow* _chatWin;
    NSTextView* _chatLog;
    NSTextField* _chatInput;
    NSMutableArray<NSString*>* _chatMsgs;
    // 通知 / 手动添加
    NSWindow *_notifyWin, *_addWin;
    NSTextField *_notifyInput, *_addId, *_addName, *_addCls;
    // 更新
    BOOL _updBusy;
    NSWindow* _updWin;
    NSProgressIndicator* _updProg;
}

// ---------- 启动 ----------

- (void)applicationDidFinishLaunching:(NSNotification*)n {
    curl_global_init(CURL_GLOBAL_DEFAULT);
    _q = dispatch_queue_create("easycall.net", DISPATCH_QUEUE_SERIAL);
    _ctl = [NSMutableDictionary dictionary];
    _history = [NSMutableArray array];
    _chatMsgs = [NSMutableArray array];
    _presence = -1;

    [self buildMenu];
    [self buildWindow];
    [self buildStatusItem];
    [self loadStudents];
    [self startNet];
    [self layout];
    [self updateStatus];

    _tStatus = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(updateStatus) userInfo:nil repeats:YES];
    _tPing = [NSTimer scheduledTimerWithTimeInterval:10 target:self selector:@selector(ping) userInfo:nil repeats:YES];

    [self askTeacherName];
    if (CfgStr(@"update.autocheck", "1") != "0") {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self checkUpdate:NO];
        });
    }
    [[NSFileManager defaultManager] removeItemAtPath:[BundlePath() stringByAppendingString:@".old-update"] error:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)app { return NO; }

- (BOOL)applicationShouldHandleReopen:(NSApplication*)app hasVisibleWindows:(BOOL)flag {
    [self showMain:nil];
    return YES;
}

- (void)applicationWillTerminate:(NSNotification*)n {
    [self saveNetFields];
    [self saveStudents];
    if (_net) _net->Stop();
    _net.reset();
    curl_global_cleanup();
}

- (void)askTeacherName {
    NSAlert* a = [[NSAlert alloc] init];
    a.messageText = @"进入 EasyCall - 教师端";
    a.informativeText = @"请输入教师姓名(叫号时大屏会显示, 可留空)";
    NSTextField* f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    std::string saved = CfgStr(@"net.teacher_name", "");
    f.stringValue = NS(saved == "教师" ? "" : saved);
    a.accessoryView = f;
    [a addButtonWithTitle:@"进入叫号"];
    a.window.initialFirstResponder = f;
    [a runModal];
    std::string nm = TrimU8(f.stringValue);
    _teacher = nm.empty() ? (saved.empty() ? "教师" : saved) : nm;
    CfgSet(@"net.teacher_name", _teacher);
    [self updateStatus];
}

- (void)buildMenu {
    NSMenu* bar = [[NSMenu alloc] init];

    NSMenuItem* appItem = [[NSMenuItem alloc] init];
    NSMenu* app = [[NSMenu alloc] init];
    [app addItemWithTitle:@"关于 EasyCall 教师端" action:@selector(about:) keyEquivalent:@""].target = self;
    [app addItemWithTitle:@"检查更新…" action:@selector(menuCheckUpdate:) keyEquivalent:@""].target = self;
    [app addItemWithTitle:@"修改教师姓名…" action:@selector(changeName:) keyEquivalent:@""].target = self;
    [app addItem:[NSMenuItem separatorItem]];
    [app addItemWithTitle:@"隐藏" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"退出 EasyCall" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = app;
    [bar addItem:appItem];

    NSMenuItem* fileItem = [[NSMenuItem alloc] init];
    NSMenu* file = [[NSMenu alloc] initWithTitle:@"名单"];
    [file addItemWithTitle:@"导入 Excel / CSV…" action:@selector(doImport:) keyEquivalent:@"o"].target = self;
    [file addItemWithTitle:@"手动添加…" action:@selector(showAdd:) keyEquivalent:@"n"].target = self;
    NSMenuItem* call = [file addItemWithTitle:@"叫号" action:@selector(onCall:) keyEquivalent:@"\r"];
    call.target = self;
    fileItem.submenu = file;
    [bar addItem:fileItem];

    // 没有"编辑"菜单时, 文本框里的 ⌘C / ⌘V 不会生效
    NSMenuItem* editItem = [[NSMenuItem alloc] init];
    NSMenu* edit = [[NSMenu alloc] initWithTitle:@"编辑"];
    [edit addItemWithTitle:@"撤销" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"重做" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:[NSMenuItem separatorItem]];
    [edit addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"拷贝" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = edit;
    [bar addItem:editItem];

    NSMenuItem* winItem = [[NSMenuItem alloc] init];
    NSMenu* win = [[NSMenu alloc] initWithTitle:@"窗口"];
    [win addItemWithTitle:@"最小化" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [win addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    [win addItem:[NSMenuItem separatorItem]];
    [win addItemWithTitle:@"教师端主窗口" action:@selector(showMain:) keyEquivalent:@"1"].target = self;
    [win addItemWithTitle:@"对话" action:@selector(showChat:) keyEquivalent:@"d"].target = self;
    winItem.submenu = win;
    [bar addItem:winItem];
    NSApp.windowsMenu = win;
    NSApp.mainMenu = bar;
}

- (NSButton*)button:(NSString*)title action:(SEL)sel key:(NSString*)key {
    NSButton* b = [NSButton buttonWithTitle:title target:self action:sel];
    b.bezelStyle = NSBezelStyleRounded;
    b.controlSize = NSControlSizeLarge;
    [_root addSubview:b];
    _ctl[key] = b;
    return b;
}

- (NSTextField*)field:(NSString*)key value:(const std::string&)v {
    NSTextField* f = [[NSTextField alloc] initWithFrame:NSZeroRect];
    f.stringValue = NS(v);
    f.delegate = self;
    [_root addSubview:f];
    _ctl[key] = f;
    return f;
}

- (NSTextField*)label:(NSString*)s key:(NSString*)key bold:(BOOL)bold {
    NSTextField* l = [NSTextField labelWithString:s];
    if (bold) l.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    [_root addSubview:l];
    _ctl[key] = l;
    return l;
}

- (NSScrollView*)scrollFor:(NSTableView*)t key:(NSString*)key {
    NSScrollView* sv = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    sv.hasVerticalScroller = YES;
    sv.borderType = NSBezelBorder;
    sv.documentView = t;
    [_root addSubview:sv];
    _ctl[key] = sv;
    return sv;
}

- (void)buildWindow {
    _win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1150, 720)
                                       styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                 NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
    _win.title = @"EasyCall 班级叫号系统 - 教师端";
    _win.delegate = self;
    _win.releasedWhenClosed = NO;
    _win.minSize = NSMakeSize(1000, 600);
    _root = [[FlipView alloc] initWithFrame:NSMakeRect(0, 0, 1150, 720)];
    _win.contentView = _root;

    // 第一行: 名单管理
    [self button:@"导入Excel" action:@selector(doImport:) key:@"import"];
    [self button:@"手动添加" action:@selector(showAdd:) key:@"manual"];
    [self button:@"全选" action:@selector(selAll:) key:@"selall"];
    [self button:@"全不选" action:@selector(selNone:) key:@"selnone"];
    [self button:@"反选" action:@selector(selInvert:) key:@"invert"];
    [self button:@"删除选中" action:@selector(delChecked:) key:@"del"];
    [self button:@"对话" action:@selector(showChat:) key:@"chat"];
    [self button:@"通知大屏" action:@selector(showNotify:) key:@"notify"];
    [self button:@"检查更新" action:@selector(menuCheckUpdate:) key:@"upd"];

    // 第二行: 叫号操作
    NSButton* call = [self button:@"叫 号" action:@selector(onCall:) key:@"call"];
    call.font = [NSFont boldSystemFontOfSize:17];
    call.bezelColor = [NSColor controlAccentColor];
    call.toolTip = @"⌘↩";
    [self button:@"发送清屏" action:@selector(onClear:) key:@"clear"];
    [self button:@"一键黑屏" action:@selector(onBlack:) key:@"black"];
    _ckCls = [NSButton checkboxWithTitle:@"大屏显示班级/备注" target:self action:@selector(clsChanged:)];
    _ckCls.state = CfgStr(@"net.show_cls", "1") != "0" ? NSControlStateValueOn : NSControlStateValueOff;
    [_root addSubview:_ckCls];
    _ctl[@"ckcls"] = _ckCls;
    [self label:@"地点:" key:@"lblplace" bold:NO];
    _edPlace = [self field:@"place" value:CfgStr(@"net.place", "台前")];

    // 学生名单
    _table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.gridStyleMask = NSTableViewSolidVerticalGridLineMask;
    _table.allowsMultipleSelection = YES;
    _table.rowHeight = 22;
    struct { NSString* ident; NSString* title; CGFloat w; } cols[] = {
        { @"chk", @"", 30 }, { @"id", @"学号", 100 }, { @"name", @"姓名", 180 }, { @"cls", @"班级/备注", 260 } };
    for (auto& c : cols) {
        NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:c.ident];
        col.title = c.title;
        col.width = c.w;
        if ([c.ident isEqualToString:@"chk"]) {
            NSButtonCell* cell = [[NSButtonCell alloc] init];
            [cell setButtonType:NSButtonTypeSwitch];
            cell.title = @"";
            col.dataCell = cell;
            col.resizingMask = NSTableColumnNoResizing;
        } else {
            col.editable = NO;
        }
        [_table addTableColumn:col];
    }
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.action = @selector(tableClicked:);   // 点击整行即可勾选/取消
    [self scrollFor:_table key:@"lv"];

    // 右侧: 网络连接
    [self label:@"网络连接" key:@"lblnet" bold:YES];
    _rbLan = [NSButton radioButtonWithTitle:@"局域网直连" target:self action:@selector(modeChanged:)];
    _rbRelay = [NSButton radioButtonWithTitle:@"服务器中转(跨网络)" target:self action:@selector(modeChanged:)];
    bool relay = CfgStr(@"net.mode", "lan") == "relay";
    _rbLan.state = relay ? NSControlStateValueOff : NSControlStateValueOn;
    _rbRelay.state = relay ? NSControlStateValueOn : NSControlStateValueOff;
    [_root addSubview:_rbLan];
    [_root addSubview:_rbRelay];
    _ctl[@"rblan"] = _rbLan;
    _ctl[@"rbrelay"] = _rbRelay;

    _comboBoard = [[NSComboBox alloc] initWithFrame:NSZeroRect];
    _comboBoard.placeholderString = @"教室端 IP, 如 192.168.1.20";
    _comboBoard.delegate = self;
    std::string host = CfgStr(@"net.lan_host", "");
    if (!host.empty()) {
        [_comboBoard addItemWithObjectValue:NS(host)];
        _comboBoard.stringValue = NS(host);
    }
    [_root addSubview:_comboBoard];
    _ctl[@"combo"] = _comboBoard;
    [self button:@"扫描教室" action:@selector(doScan:) key:@"scan"];

    [self label:@"服务器地址 (例: http://IP:host/)" key:@"lblbase" bold:NO];
    _edBase = [self field:@"base" value:CfgStr(@"net.relay_base", "")];
    [self label:@"房间号(与大屏端一致)" key:@"lblroom" bold:NO];
    _edRoom = [self field:@"room" value:CfgStr(@"net.room", "101")];
    [self button:@"测试连接" action:@selector(doTest:) key:@"test"];

    // 右侧: 叫号历史
    [self label:@"叫号历史" key:@"lblhist" bold:YES];
    _histTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _histTable.headerView = nil;
    NSTableColumn* hc = [[NSTableColumn alloc] initWithIdentifier:@"h"];
    hc.editable = NO;
    hc.resizingMask = NSTableColumnAutoresizingMask;
    [_histTable addTableColumn:hc];
    _histTable.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    _histTable.dataSource = self;
    _histTable.delegate = self;
    [self scrollFor:_histTable key:@"hist"];

    _status = [self label:@"就绪" key:@"status" bold:NO];
    _status.textColor = [NSColor secondaryLabelColor];
    _status.lineBreakMode = NSLineBreakByTruncatingTail;

    [_win center];
    [_win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)place:(NSString*)key x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w h:(CGFloat)h {
    _ctl[key].frame = NSMakeRect(x, y, w, h);
}

- (void)show:(NSString*)key visible:(bool)v { _ctl[key].hidden = !v; }

// 与 Windows 版 Layout() 相同的坐标
- (void)layout {
    NSSize sz = _root.bounds.size;
    CGFloat W = sz.width, H = sz.height, M = 14;
    CGFloat y = 14, h1 = 34;
    [self place:@"import" x:M y:y w:108 h:h1];
    [self place:@"manual" x:M + 116 y:y w:92 h:h1];
    [self place:@"selall" x:M + 216 y:y w:62 h:h1];
    [self place:@"selnone" x:M + 286 y:y w:74 h:h1];
    [self place:@"invert" x:M + 368 y:y w:62 h:h1];
    [self place:@"del" x:M + 438 y:y w:88 h:h1];
    [self place:@"chat" x:M + 534 y:y w:70 h:h1];
    [self place:@"notify" x:M + 612 y:y w:84 h:h1];
    [self place:@"upd" x:M + 704 y:y w:84 h:h1];

    CGFloat y2 = y + h1 + 10, h2 = 44;
    [self place:@"call" x:M y:y2 w:138 h:h2];
    [self place:@"clear" x:M + 146 y:y2 w:106 h:h2];
    [self place:@"black" x:M + 260 y:y2 w:106 h:h2];
    [self place:@"ckcls" x:M + 376 y:y2 + 12 w:150 h:22];
    [self place:@"lblplace" x:M + 532 y:y2 + 13 w:44 h:20];
    [self place:@"place" x:M + 576 y:y2 + 10 w:170 h:24];

    CGFloat mainTop = y2 + h2 + 16, mainBottom = H - 34 - 8;
    CGFloat panelW = 310, panelX = W - panelW - M;
    [self place:@"lv" x:M y:mainTop w:panelX - M - 12 h:mainBottom - mainTop];
    [self place:@"status" x:M y:H - 28 w:W - 2 * M h:20];

    bool relay = _rbRelay.state == NSControlStateValueOn;
    CGFloat cY = mainTop;
    [self place:@"lblnet" x:panelX y:cY + 2 w:panelW h:22];
    [self place:@"rblan" x:panelX + 6 y:cY + 28 w:130 h:22];
    [self place:@"rbrelay" x:panelX + 6 y:cY + 54 w:210 h:22];
    for (NSString* k in @[ @"combo", @"scan" ]) [self show:k visible:!relay];
    for (NSString* k in @[ @"lblbase", @"base", @"lblroom", @"room", @"test" ]) [self show:k visible:relay];
    if (!relay) {
        [self place:@"combo" x:panelX + 6 y:cY + 86 w:panelW - 6 - 10 - 86 h:26];
        [self place:@"scan" x:panelX + panelW - 90 y:cY + 83 w:90 h:32];
    } else {
        [self place:@"lblbase" x:panelX + 6 y:cY + 84 w:panelW - 12 h:18];
        [self place:@"base" x:panelX + 6 y:cY + 104 w:panelW - 12 h:24];
        [self place:@"lblroom" x:panelX + 6 y:cY + 134 w:panelW - 12 h:18];
        [self place:@"room" x:panelX + 6 y:cY + 154 w:panelW - 12 - 10 - 96 h:24];
        [self place:@"test" x:panelX + panelW - 100 y:cY + 150 w:100 h:32];
    }
    [self place:@"lblhist" x:panelX y:cY + 186 w:panelW h:22];
    [self place:@"hist" x:panelX + 6 y:cY + 210 w:panelW - 12 h:mainBottom - cY - 214];
    [_histTable sizeLastColumnToFit];
}

- (void)windowDidResize:(NSNotification*)n {
    if (n.object == _win) [self layout];
}

- (void)buildStatusItem {
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
    NSImage* img = [NSImage imageWithSystemSymbolName:@"person.wave.2.fill" accessibilityDescription:@"EasyCall"];
    if (!img) img = [NSImage imageWithSystemSymbolName:@"megaphone.fill" accessibilityDescription:@"EasyCall"];
    if (img) _statusItem.button.image = img;
    else _statusItem.button.title = @"叫";
    _statusItem.button.toolTip = @"EasyCall 教师端";
    NSMenu* m = [[NSMenu alloc] init];
    [m addItemWithTitle:@"显示主窗口" action:@selector(showMain:) keyEquivalent:@""].target = self;
    [m addItemWithTitle:@"对话" action:@selector(showChat:) keyEquivalent:@""].target = self;
    [m addItem:[NSMenuItem separatorItem]];
    [m addItemWithTitle:@"重启应用" action:@selector(restartApp:) keyEquivalent:@""].target = self;
    [m addItemWithTitle:@"关闭应用" action:@selector(terminate:) keyEquivalent:@""];
    _statusItem.menu = m;
}

// 关闭主窗口只是隐藏, 与 Windows 版一致: 程序继续在菜单栏运行, 继续接收大屏消息
- (BOOL)windowShouldClose:(NSWindow*)w {
    if (w == _win) { [_win orderOut:nil]; return NO; }
    return YES;
}

- (void)showMain:(id)s {
    if (_win.miniaturized) [_win deminiaturize:nil];
    [_win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)restartApp:(id)s { RelaunchSelf(); }

- (void)changeName:(id)s { [self askTeacherName]; }

- (void)about:(id)s {
    Alert(@"EasyCall 教师端",
          [NSString stringWithFormat:@"版本 %s (macOS %s)\nhttps://github.com/QuintinZong/EasyCall", EC_VERSION_STR, EC_MAC_ARCH],
          NSAlertStyleInformational);
}

// ---------- 状态栏 / 历史 ----------

- (void)setStatus:(NSString*)s { _status.stringValue = s; }

- (void)updateStatus {
    if (!_net) return;
    NSString* s;
    if (_rbRelay.state == NSControlStateValueOn) {
        NSString* on = _presence < 0 ? @"未知" : _presence <= 25 ? @"在线" : @"离线";
        s = [NSString stringWithFormat:@"模式: 服务器中转 | 大屏: %@ | 学生: %zu 人 | 教师: %@", on, _students.size(), NS(_teacher)];
    } else {
        NSString* st = _lanUp ? _comboBoard.stringValue : @"未连接";
        s = [NSString stringWithFormat:@"模式: 局域网直连 | 教室端: %@ | 学生: %zu 人 | 教师: %@", st, _students.size(), NS(_teacher)];
    }
    [self setStatus:s];
}

- (void)histAdd:(const std::string&)line {
    [_history addObject:NS(line)];
    while (_history.count > 300) [_history removeObjectAtIndex:0];
    [_histTable reloadData];
    [_histTable scrollRowToVisible:(NSInteger)_history.count - 1];
}

// ---------- 表格数据源 ----------

- (NSInteger)numberOfRowsInTableView:(NSTableView*)t {
    return t == _table ? (NSInteger)_students.size() : (NSInteger)_history.count;
}

- (id)tableView:(NSTableView*)t objectValueForTableColumn:(NSTableColumn*)col row:(NSInteger)row {
    if (t == _histTable) return _history[(NSUInteger)row];
    if ((size_t)row >= _students.size()) return nil;
    const ec::Student& s = _students[(size_t)row];
    NSString* k = col.identifier;
    if ([k isEqualToString:@"chk"]) return @(_checked[(size_t)row] ? NSControlStateValueOn : NSControlStateValueOff);
    if ([k isEqualToString:@"id"]) return NS(s.id);
    if ([k isEqualToString:@"name"]) return NS(s.name);
    return NS(s.cls);
}

- (void)tableView:(NSTableView*)t setObjectValue:(id)v forTableColumn:(NSTableColumn*)col row:(NSInteger)row {
    if (t == _table && [col.identifier isEqualToString:@"chk"] && (size_t)row < _checked.size())
        _checked[(size_t)row] = [v integerValue] == NSControlStateValueOn;
}

- (void)tableClicked:(id)s {
    NSInteger row = _table.clickedRow, col = _table.clickedColumn;
    if (row < 0 || (size_t)row >= _checked.size()) return;
    if (col >= 0 && [_table.tableColumns[(NSUInteger)col].identifier isEqualToString:@"chk"]) return;   // 复选框自己处理
    _checked[(size_t)row] = !_checked[(size_t)row];
    [_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                      columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}

- (void)setAll:(int)mode {   // 1 全选, 0 全不选, -1 反选
    for (size_t i = 0; i < _checked.size(); i++) _checked[i] = mode < 0 ? !_checked[i] : mode == 1;
    [_table reloadData];
}
- (void)selAll:(id)s { [self setAll:1]; }
- (void)selNone:(id)s { [self setAll:0]; }
- (void)selInvert:(id)s { [self setAll:-1]; }

// ---------- 名单 ----------

- (void)studentsChanged {
    _checked.assign(_students.size(), false);
    [_table reloadData];
    [self saveStudents];
    [self updateStatus];
}

- (void)saveStudents {
    NSMutableArray* arr = [NSMutableArray array];
    for (auto& s : _students) [arr addObject:@{ @"i" : NS(s.id), @"n" : NS(s.name), @"c" : NS(s.cls) }];
    NSData* d = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
    [d writeToFile:StudentsFile() atomically:YES];
}

- (void)loadStudents {
    _students.clear();
    NSData* d = [NSData dataWithContentsOfFile:StudentsFile()];
    NSArray* arr = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([arr isKindOfClass:[NSArray class]]) {
        for (NSDictionary* o in arr) {
            if (![o isKindOfClass:[NSDictionary class]]) continue;
            ec::Student s{ JStr(o[@"i"]), JStr(o[@"n"]), JStr(o[@"c"]) };
            if (!s.id.empty() || !s.name.empty()) _students.push_back(s);
        }
    }
    _checked.assign(_students.size(), false);
    [_table reloadData];
}

- (void)doImport:(id)sender {
    NSOpenPanel* p = [NSOpenPanel openPanel];
    p.message = @"选择学生名单: 前两列为 学号 / 姓名, 第三列可选 班级/备注";
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    p.allowedFileTypes = @[ @"xlsx", @"csv", @"txt" ];
#pragma clang diagnostic pop
    if ([p runModal] != NSModalResponseOK) return;
    NSString* path = p.URL.path;
    std::vector<XRow> rows;
    std::wstring err;
    if (!ImportSpreadsheet(ToW(path), rows, err)) {
        Alert(@"导入失败", NS(FromW(err)), NSAlertStyleWarning);
        return;
    }
    _students.clear();
    for (auto& r : rows) _students.push_back({ FromW(r.id), FromW(r.name), FromW(r.cls) });
    [self studentsChanged];
    [self setStatus:[NSString stringWithFormat:@"已导入 %zu 名学生", _students.size()]];
    [self histAdd:ec::NowTime() + " 导入名单 " + std::to_string(_students.size()) + " 人: " + U8(path.lastPathComponent)];
}

- (void)delChecked:(id)s {
    size_t n = 0;
    for (bool c : _checked) n += c;
    if (!n) { Alert(@"提示", @"请先勾选要删除的学生", NSAlertStyleInformational); return; }
    NSAlert* a = [[NSAlert alloc] init];
    a.messageText = [NSString stringWithFormat:@"删除勾选的 %zu 名学生?", n];
    [a addButtonWithTitle:@"删除"];
    [a addButtonWithTitle:@"取消"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    std::vector<ec::Student> keep;
    for (size_t i = 0; i < _students.size(); i++) if (!_checked[i]) keep.push_back(_students[i]);
    _students = keep;
    [self studentsChanged];
}

- (void)showAdd:(id)sender {
    if (!_addWin) {
        _addWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 340, 190)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
        _addWin.title = @"手动添加学生";
        _addWin.releasedWhenClosed = NO;
        NSView* cv = _addWin.contentView;
        auto row = [&](NSString* t, CGFloat y) {
            [cv addSubview:Label(t, NSMakeRect(18, y + 3, 110, 18))];
            NSTextField* f = [[NSTextField alloc] initWithFrame:NSMakeRect(130, y, 190, 24)];
            [cv addSubview:f];
            return f;
        };
        _addId = row(@"学号:", 146);
        _addName = row(@"姓名:", 114);
        _addCls = row(@"班级/备注(可选):", 82);
        _addId.nextKeyView = _addName;
        _addName.nextKeyView = _addCls;
        _addCls.nextKeyView = _addId;
        NSButton* ok = [NSButton buttonWithTitle:@"添加" target:self action:@selector(addOk:)];
        ok.frame = NSMakeRect(60, 20, 100, 32);
        ok.keyEquivalent = @"\r";
        [cv addSubview:ok];
        NSButton* done = [NSButton buttonWithTitle:@"完成" target:self action:@selector(addDone:)];
        done.frame = NSMakeRect(180, 20, 100, 32);
        done.keyEquivalent = @"\033";
        [cv addSubview:done];
        [_addWin center];
    }
    [_addWin makeKeyAndOrderFront:nil];
    [_addWin makeFirstResponder:_addId];
}

- (void)addOk:(id)s {
    ec::Student st{ TrimU8(_addId.stringValue), TrimU8(_addName.stringValue), TrimU8(_addCls.stringValue) };
    if (st.name.empty()) { Alert(@"提示", @"请输入学生姓名", NSAlertStyleInformational); return; }
    _students.push_back(st);
    [self studentsChanged];
    [self histAdd:ec::NowTime() + " 手动添加: " + st.name + (st.id.empty() ? "" : "(" + st.id + ")")];
    _addId.stringValue = _addName.stringValue = _addCls.stringValue = @"";
    [_addWin makeFirstResponder:_addId];
}

- (void)addDone:(id)s { [_addWin orderOut:nil]; }

// ---------- 网络 ----------

- (ec::NetConfig)netConfigFromUI {
    ec::NetConfig c;
    c.relay = _rbRelay.state == NSControlStateValueOn;
    c.lanHost = TrimU8(_comboBoard.stringValue);
    c.base = TrimU8(_edBase.stringValue);
    if (!c.base.empty() && c.base.back() != '/') c.base += '/';
    c.room = TrimU8(_edRoom.stringValue);
    return c;
}

- (void)saveNetFields {
    ec::NetConfig c = [self netConfigFromUI];
    CfgSet(@"net.mode", c.relay ? "relay" : "lan");
    CfgSet(@"net.lan_host", c.lanHost);
    CfgSet(@"net.relay_base", c.base);
    CfgSet(@"net.room", c.room);
    CfgSet(@"net.place", TrimU8(_edPlace.stringValue));
}

- (void)pushConfig {
    if (_net) _net->SetConfig([self netConfigFromUI]);
    [self saveNetFields];
}

- (void)startNet {
    __weak AppDelegate* ws = self;
    ec::TeacherEvents ev;
    ev.onChat = [ws](const std::string& sender, const std::string& text) {
        NSString *a = NS(sender), *b = NS(text);
        dispatch_async(dispatch_get_main_queue(), ^{ [ws chatAppend:a text:b popup:YES]; });
    };
    ev.onPresence = [ws](long sec) {
        dispatch_async(dispatch_get_main_queue(), ^{ [ws presenceChanged:sec]; });
    };
    ev.onLanState = [ws](bool up) {
        dispatch_async(dispatch_get_main_queue(), ^{ [ws lanStateChanged:up]; });
    };
    _net = std::make_shared<ec::TeacherNet>(ev);
    _net->SetConfig([self netConfigFromUI]);
    _net->Start();
}

- (void)presenceChanged:(long)sec { _presence = sec; }
- (void)lanStateChanged:(BOOL)up { _lanUp = up; }

- (void)controlTextDidChange:(NSNotification*)n {
    if (n.object == _edPlace) CfgSet(@"net.place", TrimU8(_edPlace.stringValue));
    else [self pushConfig];
}

- (void)comboBoxSelectionDidChange:(NSNotification*)n {
    // 选中项变化时 stringValue 还没更新, 稍后再读
    dispatch_async(dispatch_get_main_queue(), ^{ [self pushConfig]; });
}

- (void)modeChanged:(id)s {
    [self pushConfig];
    _presence = -1;
    [self layout];
    [self updateStatus];
}

- (void)clsChanged:(id)s { CfgSet(@"net.show_cls", _ckCls.state == NSControlStateValueOn ? "1" : "0"); }

- (void)ping {
    std::shared_ptr<ec::TeacherNet> net = _net;
    if (net) dispatch_async(_q, ^{ net->Ping(); });
}

// 在后台串行队列发送, 结果回到主线程
- (void)send:(const std::string&)payload done:(void (^)(bool ok, NSString* err))done {
    [self pushConfig];
    std::shared_ptr<ec::TeacherNet> net = _net;
    std::string p = payload;
    dispatch_async(_q, ^{
        std::string err;
        bool ok = net->Send(p, err);
        NSString* e = NS(err);
        dispatch_async(dispatch_get_main_queue(), ^{
            done(ok, e);
            [self updateStatus];
        });
    });
}

- (void)onCall:(id)sender {
    std::vector<ec::Student> items;
    for (size_t i = 0; i < _students.size(); i++) if (_checked[i]) items.push_back(_students[i]);
    if (items.empty()) {
        Alert(@"提示", @"请先勾选要叫号的学生(可同时勾选多个)", NSAlertStyleInformational);
        return;
    }
    std::string place = TrimU8(_edPlace.stringValue);
    if (place.empty()) place = "办公室";
    CfgSet(@"net.place", place);
    std::string teacher = _teacher;
    [self setStatus:@"正在发送叫号…"];
    [self send:ec::BuildCallPayload(place, teacher, items, _ckCls.state == NSControlStateValueOn)
          done:^(bool ok, NSString* err) {
              if (!ok) { Alert(@"叫号发送失败", err, NSAlertStyleWarning); return; }
              std::string names;
              for (auto& it : items) {
                  if (!names.empty()) names += "、";
                  names += it.name;
                  if (!it.id.empty()) names += "(" + it.id + ")";
              }
              [self histAdd:ec::NowTime() + " 叫号 " + std::to_string(items.size()) + " 人 → " + place + " [" + teacher + "]: " + names];
              [self setAll:0];
          }];
}

- (void)onClear:(id)s {
    [self send:"CLEAR" done:^(bool ok, NSString* err) {
        if (!ok) Alert(@"清屏发送失败", err, NSAlertStyleWarning);
        else [self histAdd:ec::NowTime() + " 已发送清屏"];
    }];
}

- (void)onBlack:(id)s {
    [self send:"BLACK" done:^(bool ok, NSString* err) {
        if (!ok) Alert(@"发送失败", err, NSAlertStyleWarning);
        else [self histAdd:ec::NowTime() + " 已发送一键黑屏"];
    }];
}

- (void)doScan:(id)sender {
    NSButton* b = (NSButton*)_ctl[@"scan"];
    b.enabled = NO;
    [self setStatus:@"正在扫描局域网中的教室大屏(3秒)…"];
    dispatch_async(_q, ^{
        std::vector<ec::BoardInfo> boards;
        ec::DiscoverBoards(boards, 3000);
        dispatch_async(dispatch_get_main_queue(), ^{
            b.enabled = YES;
            [self->_comboBoard removeAllItems];
            for (auto& bd : boards) {
                std::string s = bd.ip + ":" + std::to_string(bd.port);
                if (!bd.name.empty()) s += "  (" + bd.name + ")";
                [self->_comboBoard addItemWithObjectValue:NS(s)];
            }
            if (!boards.empty()) {
                [self->_comboBoard selectItemAtIndex:0];
                self->_comboBoard.stringValue = [self->_comboBoard itemObjectValueAtIndex:0];
                [self pushConfig];
                [self setStatus:[NSString stringWithFormat:@"发现 %zu 台教室大屏, 已选第一台", boards.size()]];
            } else {
                [self setStatus:@"未发现教室大屏: 请确认大屏端已启动且同一局域网(也可直接在框中输入大屏IP)"];
            }
        });
    });
}

- (void)doTest:(id)sender {
    [self pushConfig];
    [self setStatus:@"正在测试中转服务器…"];
    std::shared_ptr<ec::TeacherNet> net = _net;
    dispatch_async(_q, ^{
        std::string msg, err;
        bool ok = net->TestServer(msg, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) {
                Alert(@"测试结果", NS(msg), NSAlertStyleInformational);
                [self setStatus:@"中转服务器测试完成"];
            } else {
                Alert(@"服务器测试失败", NS(err), NSAlertStyleWarning);
                [self setStatus:@"中转服务器测试失败"];
            }
        });
    });
}

// ---------- 对话 ----------

- (void)showChat:(id)s { [self ensureChat:YES]; }

- (void)ensureChat:(BOOL)focus {
    if (!_chatWin) {
        NSRect f = _win.frame;
        _chatWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(NSMinX(f) + 60, NSMaxY(f) - 620, 540, 540)
                                               styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                         NSWindowStyleMaskResizable
                                                 backing:NSBackingStoreBuffered
                                                   defer:NO];
        _chatWin.title = @"对话 - 教师端";
        _chatWin.releasedWhenClosed = NO;
        NSView* cv = _chatWin.contentView;

        NSScrollView* sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(8, 52, 524, 480)];
        sv.hasVerticalScroller = YES;
        sv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _chatLog = [[NSTextView alloc] initWithFrame:sv.contentView.bounds];
        _chatLog.editable = NO;
        _chatLog.font = [NSFont systemFontOfSize:14];
        _chatLog.autoresizingMask = NSViewWidthSizable;
        _chatLog.verticallyResizable = YES;
        _chatLog.horizontallyResizable = NO;
        _chatLog.textContainer.widthTracksTextView = YES;
        sv.documentView = _chatLog;
        [cv addSubview:sv];

        _chatInput = [[NSTextField alloc] initWithFrame:NSMakeRect(8, 12, 444, 30)];
        _chatInput.font = [NSFont systemFontOfSize:14];
        _chatInput.placeholderString = @"输入消息, 回车发送";
        _chatInput.target = self;
        _chatInput.action = @selector(sendChat:);
        _chatInput.autoresizingMask = NSViewWidthSizable;
        [cv addSubview:_chatInput];

        NSButton* send = [NSButton buttonWithTitle:@"发送" target:self action:@selector(sendChat:)];
        send.frame = NSMakeRect(460, 10, 72, 34);
        send.autoresizingMask = NSViewMinXMargin;
        [cv addSubview:send];

        for (NSString* line in _chatMsgs) [self chatLogAppend:line];
    }
    [_chatWin makeKeyAndOrderFront:nil];
    if (focus) {
        [NSApp activateIgnoringOtherApps:YES];
        [_chatWin makeFirstResponder:_chatInput];
    }
}

- (void)chatLogAppend:(NSString*)line {
    if (!_chatLog) return;
    NSAttributedString* a = [[NSAttributedString alloc]
        initWithString:[line stringByAppendingString:@"\n"]
            attributes:@{ NSFontAttributeName : [NSFont systemFontOfSize:14], NSForegroundColorAttributeName : [NSColor labelColor] }];
    [_chatLog.textStorage appendAttributedString:a];
    [_chatLog scrollToEndOfDocument:nil];
}

- (void)chatAppend:(NSString*)sender text:(NSString*)text popup:(BOOL)popup {
    NSString* line = [NSString stringWithFormat:@"%@ %@: %@", NS(ec::NowTime()), sender, text];
    [_chatMsgs addObject:line];
    while (_chatMsgs.count > 500) [_chatMsgs removeObjectAtIndex:0];
    [self chatLogAppend:line];
    if (popup) [self ensureChat:NO];
}

- (void)sendChat:(id)s {
    NSString* t = [_chatInput.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length) return;
    _chatInput.stringValue = @"";
    [self pushConfig];
    std::shared_ptr<ec::TeacherNet> net = _net;
    std::string teacher = _teacher, text = U8(t);
    dispatch_async(_q, ^{
        std::string err;
        bool ok = net->SendChat(teacher, text, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) [self chatAppend:NS(teacher) text:t popup:NO];
            else [self chatAppend:@"系统" text:NS("发送失败: " + err) popup:NO];
        });
    });
}

// ---------- 通知大屏 ----------

- (void)showNotify:(id)sender {
    if (!_notifyWin) {
        _notifyWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 380, 150)
                                                 styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
        _notifyWin.title = @"通知大屏";
        _notifyWin.releasedWhenClosed = NO;
        NSView* cv = _notifyWin.contentView;
        [cv addSubview:Label(@"通知内容(会在大屏上全屏大字显示)", NSMakeRect(18, 112, 340, 20))];
        _notifyInput = [[NSTextField alloc] initWithFrame:NSMakeRect(18, 78, 344, 26)];
        _notifyInput.target = self;
        _notifyInput.action = @selector(sendNotify:);   // 回车发送
        [cv addSubview:_notifyInput];
        NSButton* ok = [NSButton buttonWithTitle:@"发送通知" target:self action:@selector(sendNotify:)];
        ok.frame = NSMakeRect(60, 20, 130, 32);
        [cv addSubview:ok];
        NSButton* cancel = [NSButton buttonWithTitle:@"关闭" target:self action:@selector(closeNotify:)];
        cancel.frame = NSMakeRect(200, 20, 110, 32);
        cancel.keyEquivalent = @"\033";
        [cv addSubview:cancel];
        [_notifyWin center];
    }
    [_notifyWin makeKeyAndOrderFront:nil];
    [_notifyWin makeFirstResponder:_notifyInput];
}

- (void)closeNotify:(id)s { [_notifyWin orderOut:nil]; }

- (void)sendNotify:(id)s {
    NSString* t = [_notifyInput.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length) return;
    _notifyInput.stringValue = @"";
    [self pushConfig];
    std::shared_ptr<ec::TeacherNet> net = _net;
    std::string teacher = _teacher, text = U8(t);
    dispatch_async(_q, ^{
        std::string err;
        bool ok = net->SendNotify(teacher, text, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) [self chatAppend:NS(teacher + "(通知)") text:t popup:NO];
            else {
                [self chatAppend:@"系统" text:NS("通知发送失败: " + err) popup:NO];
                Alert(@"通知发送失败", NS(err), NSAlertStyleWarning);
            }
        });
    });
}

// ---------- 在线更新 ----------
// 流程: 读 version.txt -> 比较版本 -> 下载 zip 并按 SHA256SUMS-macOS.txt 校验 -> ditto 解压
//       -> 后台脚本等本进程退出后替换 .app(失败回滚) -> 重新打开

- (void)menuCheckUpdate:(id)s { [self checkUpdate:YES]; }

- (void)checkUpdate:(BOOL)manual {
    if (_updBusy) return;
    _updBusy = YES;
    ec::UpdateSettings us = LoadUpdateSettings();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        std::string remote, base, err;
        bool ok = ec::UpdateCheck(us, remote, base, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_updBusy = NO;
            if (ok && ec::VersionCompare(remote, EC_VERSION_STR) > 0) {
                [self promptUpdate:remote base:base];
            } else if (manual) {
                if (ok) Alert(@"检查更新", NS("已是最新版本 (v" + std::string(EC_VERSION_STR) + ")"), NSAlertStyleInformational);
                else Alert(@"检查更新失败", NS(err), NSAlertStyleWarning);
            }
        });
    });
}

- (void)promptUpdate:(const std::string&)remote base:(const std::string&)base {
    NSAlert* a = [[NSAlert alloc] init];
    a.messageText = NS("发现新版本 " + remote + "    (当前 v" + EC_VERSION_STR + ")");
    a.informativeText = @"点击[立即更新]将自动下载、校验并替换程序, 完成后自动重启。";
    [a addButtonWithTitle:@"立即更新"];
    [a addButtonWithTitle:@"稍后"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;

    NSString* app = BundlePath();
    NSString* parent = app.stringByDeletingLastPathComponent;
    if (IsTranslocated() || access(parent.fileSystemRepresentation, W_OK) != 0 ||
        access(app.fileSystemRepresentation, W_OK) != 0) {
        Alert(@"无法自动更新",
              @"当前位置没有写入权限。请先把「EasyCall 教师端」拖到「应用程序」文件夹再打开, 或到 GitHub Releases 手动下载新版 dmg。",
              NSAlertStyleWarning);
        return;
    }
    [self runUpdate:base];
}

- (void)runUpdate:(const std::string&)base {
    _updBusy = YES;
    _updWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 380, 110)
                                          styleMask:NSWindowStyleMaskTitled
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _updWin.title = @"EasyCall 正在更新";
    _updWin.releasedWhenClosed = NO;
    [_updWin.contentView addSubview:Label(@"正在下载并校验新版本...", NSMakeRect(24, 66, 332, 20))];
    _updProg = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(24, 36, 332, 20)];
    _updProg.indeterminate = NO;
    _updProg.minValue = 0;
    _updProg.maxValue = 100;
    [_updWin.contentView addSubview:_updProg];
    [_updWin center];
    [_updWin makeKeyAndOrderFront:nil];

    ec::UpdateSettings us = LoadUpdateSettings();
    NSString* work = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                                 [NSString stringWithFormat:@"easycall-update-%d", getpid()]];
    NSFileManager* fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:work error:nil];
    [fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
    std::string zip = U8([work stringByAppendingPathComponent:kUpdateAsset]);
    std::string b = base;
    __weak NSProgressIndicator* prog = _updProg;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        std::string err;
        bool ok = ec::UpdateDownloadVerified(us, b, U8(kUpdateAsset), U8(kUpdateSums), zip, err, [prog](int pct) {
            dispatch_async(dispatch_get_main_queue(), ^{ prog.doubleValue = pct; });
        });
        NSString* newApp = nil;
        if (ok) {
            // ditto 能正确保留代码签名和扩展属性, 比 unzip 可靠
            NSString* outDir = [work stringByAppendingPathComponent:@"x"];
            NSTask* t = [[NSTask alloc] init];
            t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ditto"];
            t.arguments = @[ @"-x", @"-k", NS(zip), outDir ];
            NSError* runErr = nil;
            if ([t launchAndReturnError:&runErr]) [t waitUntilExit];
            for (NSString* f in [fm contentsOfDirectoryAtPath:outDir error:nil])
                if ([f.pathExtension isEqualToString:@"app"]) newApp = [outDir stringByAppendingPathComponent:f];
            NSString* exe = newApp ? [newApp stringByAppendingPathComponent:[@"Contents/MacOS" stringByAppendingPathComponent:kExeName]] : nil;
            if (runErr || t.terminationStatus != 0 || !exe || ![fm isExecutableFileAtPath:exe]) {
                ok = false;
                err = "更新包内容无效";
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_updBusy = NO;
            [self->_updWin orderOut:nil];
            self->_updWin = nil;
            if (!ok) {
                [fm removeItemAtPath:work error:nil];
                Alert(@"更新失败", NS(err + "\n\n程序保持当前版本, 可稍后重试或到 GitHub Releases 手动下载。"),
                      NSAlertStyleWarning);
                return;
            }
            [self installAndRelaunch:newApp work:work];
        });
    });
}

- (void)installAndRelaunch:(NSString*)newApp work:(NSString*)work {
    // $1=PID $2=当前 .app $3=新 .app $4=临时目录
    // 先把旧版改名备份, 移入新版失败则回滚; 无论成功与否最后都重新打开 $2
    NSString* sh =
        @"while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done\n"
        @"bak=\"$2.old-update\"; rm -rf \"$bak\"\n"
        @"if mv \"$2\" \"$bak\"; then\n"
        @"  if mv \"$3\" \"$2\"; then rm -rf \"$bak\"; else mv \"$bak\" \"$2\"; fi\n"
        @"fi\n"
        @"rm -rf \"$4\"\n"
        @"open \"$2\"\n";
    if (!SpawnDetachedShell(sh, @[ [NSString stringWithFormat:@"%d", getpid()], BundlePath(), newApp, work ])) {
        Alert(@"更新失败", @"无法启动安装脚本", NSAlertStyleWarning);
        return;
    }
    [NSApp terminate:nil];
}

@end

int main(int argc, const char* argv[]) {
    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        AppDelegate* d = [[AppDelegate alloc] init];
        app.delegate = d;
        [app run];
    }
    return 0;
}
