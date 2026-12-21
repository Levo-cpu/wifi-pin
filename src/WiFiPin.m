// WiFiPin: get your Mac onto one specific access point (BSSID) of the Wi-Fi network you are on.
//
// macOS picks the access point itself, by signal strength, and offers no way to choose one.
// Asking for a specific access point through CoreWLAN does not work: the request is treated
// as "join this network" and the strongest access point wins. The call that can force one
// is reserved for Apple's own software.
//
// So WiFiPin works with that rule. You pick a target, the app watches its signal next to
// the strongest other access point of the network, and the moment the target leads it
// switches Wi-Fi off and on. macOS then reconnects by itself, to the strongest access
// point, which is now the target. Once connected the Mac stays there until the signal gets
// really weak, so you can carry it back to your desk.

#import <Cocoa/Cocoa.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreWLAN/CoreWLAN.h>

// The target must lead the strongest other access point by this much, in two scans in a
// row, before Wi-Fi is switched off and on. macOS picked a -45 dBm access point over a
// -50 dBm one every time, so a clear lead is needed.
static const NSInteger kLeadNeeded = 3;
// A signal reading older than this is not trusted.
static const NSTimeInterval kReadingMaxAge = 30;
// macOS answers a repeat scan within 10 seconds from its cache.
static const unsigned int kSecondsBetweenScans = 11;

static NSString *BandName(CWChannelBand band) {
    switch (band) {
        case kCWChannelBand2GHz: return @"2.4 GHz";
        case kCWChannelBand5GHz: return @"5 GHz";
        case kCWChannelBand6GHz: return @"6 GHz";
        default: return @"?";
    }
}

static NSString *WidthName(CWChannelWidth width) {
    switch (width) {
        case kCWChannelWidth20MHz: return @"20 MHz";
        case kCWChannelWidth40MHz: return @"40 MHz";
        case kCWChannelWidth80MHz: return @"80 MHz";
        case kCWChannelWidth160MHz: return @"160 MHz";
        default: return @"?";
    }
}

static BOOL SameBSSID(NSString *a, NSString *b) {
    return a.length > 0 && b.length > 0 && [a caseInsensitiveCompare:b] == NSOrderedSame;
}

@interface AppDelegate : NSObject <NSApplicationDelegate, CLLocationManagerDelegate,
                                   NSTableViewDataSource, NSTableViewDelegate>
@property NSWindow *window;
@property NSTableView *table;
@property NSTextField *statusLabel;
@property NSButton *switchButton;
@property NSButton *rescanButton;
@property CLLocationManager *locationManager;
@property CWInterface *iface;
@property NSMutableDictionary<NSString *, CWNetwork *> *found;   // newest scan record per BSSID
@property NSMutableDictionary<NSString *, NSDate *> *seenAt;     // when that record was scanned
@property NSArray<CWNetwork *> *rows;                            // strongest signal first
@property NSString *listedSSID;                                  // network the list was built for
@property (nonatomic) BOOL scanning;
@property (atomic) BOOL watching;                                // "switch when strongest" is on
@property BOOL scannedOnce;
@end

@implementation AppDelegate

#pragma mark - Start-up

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.iface = [[CWWiFiClient sharedWiFiClient] interface];
    self.found = [NSMutableDictionary dictionary];
    self.seenAt = [NSMutableDictionary dictionary];
    self.rows = @[];
    [self buildMenu];
    [self buildWindow];
    [NSApp activateIgnoringOtherApps:YES];

    // macOS only shows network names and BSSIDs to apps with Location permission.
    [self showStatus:@"Asking for Location permission (macOS hides access point addresses without it)…"];
    self.locationManager = [CLLocationManager new];
    self.locationManager.delegate = self;
    [self.locationManager requestWhenInUseAuthorization];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    return YES;
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    CLAuthorizationStatus s = manager.authorizationStatus;
    if (s == kCLAuthorizationStatusNotDetermined) return;
    if (s == kCLAuthorizationStatusDenied || s == kCLAuthorizationStatusRestricted) {
        [self showStatus:@"Location permission is off for WiFiPin, so macOS hides access point addresses. "
                         @"Turn it on in System Settings > Privacy & Security > Location Services, then reopen the app."];
        return;
    }
    if (!self.scannedOnce) {
        self.scannedOnce = YES;
        [self rescan:nil];
    }
}

#pragma mark - Window

- (void)buildMenu {
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    NSMenu *appMenu = [NSMenu new];
    [appMenu addItemWithTitle:@"Quit WiFiPin" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [bar addItem:appItem];
    NSApp.mainMenu = bar;
}

- (void)addColumn:(NSString *)identifier title:(NSString *)title width:(CGFloat)width {
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:identifier];
    column.title = title;
    column.width = width;
    column.editable = NO;
    [self.table addTableColumn:column];
}

- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 640, 480);
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                         NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"WiFiPin";
    self.window.minSize = NSMakeSize(560, 380);
    NSView *content = self.window.contentView;

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 150, 600, 310)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.usesAlternatingRowBackgroundColors = YES;
    self.table.allowsMultipleSelection = NO;
    [self addColumn:@"current" title:@"" width:80];
    [self addColumn:@"bssid" title:@"Access point (BSSID)" width:170];
    [self addColumn:@"channel" title:@"Channel" width:70];
    [self addColumn:@"band" title:@"Band" width:70];
    [self addColumn:@"width" title:@"Width" width:70];
    [self addColumn:@"signal" title:@"Signal" width:90];
    scroll.documentView = self.table;
    [content addSubview:scroll];

    self.rescanButton = [NSButton buttonWithTitle:@"Rescan" target:self action:@selector(rescan:)];
    self.rescanButton.frame = NSMakeRect(16, 106, 100, 32);
    [content addSubview:self.rescanButton];

    self.switchButton = [NSButton buttonWithTitle:@"Switch to selected when it is strongest"
                                           target:self action:@selector(toggleWatch:)];
    self.switchButton.frame = NSMakeRect(330, 106, 294, 32);
    self.switchButton.keyEquivalent = @"\r";
    self.switchButton.autoresizingMask = NSViewMinXMargin;
    [content addSubview:self.switchButton];

    self.statusLabel = [NSTextField wrappingLabelWithString:@""];
    self.statusLabel.frame = NSMakeRect(20, 14, 600, 84);
    self.statusLabel.autoresizingMask = NSViewWidthSizable;
    self.statusLabel.textColor = NSColor.secondaryLabelColor;
    [content addSubview:self.statusLabel];

    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)showStatus:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{ self.statusLabel.stringValue = text; });
}

- (void)refreshButtons {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.rescanButton.enabled = !self.scanning && !self.watching;
        self.switchButton.enabled = !self.scanning || self.watching;
        self.switchButton.title = self.watching ? @"Stop" : @"Switch to selected when it is strongest";
    });
}

- (void)setScanning:(BOOL)scanning {
    _scanning = scanning;
    [self refreshButtons];
}

#pragma mark - Table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)self.rows.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    CWNetwork *n = self.rows[(NSUInteger)row];
    NSString *key = column.identifier;
    if ([key isEqualToString:@"current"]) return SameBSSID(self.iface.bssid, n.bssid) ? @"connected" : @"";
    if ([key isEqualToString:@"bssid"]) return n.bssid ?: @"(hidden)";
    if ([key isEqualToString:@"channel"]) return @(n.wlanChannel.channelNumber);
    if ([key isEqualToString:@"band"]) return BandName(n.wlanChannel.channelBand);
    if ([key isEqualToString:@"width"]) return WidthName(n.wlanChannel.channelWidth);
    if ([key isEqualToString:@"signal"]) return [NSString stringWithFormat:@"%ld dBm", (long)n.rssiValue];
    return @"";
}

// Rebuilds the table, keeping the selected access point selected although rows move.
- (void)reloadRows {
    NSArray<CWNetwork *> *sorted;
    @synchronized (self.found) {
        sorted = [self.found.allValues sortedArrayUsingComparator:^NSComparisonResult(CWNetwork *a, CWNetwork *b) {
            if (a.rssiValue == b.rssiValue) return [a.bssid compare:b.bssid];
            return a.rssiValue > b.rssiValue ? NSOrderedAscending : NSOrderedDescending;
        }];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        NSInteger selected = self.table.selectedRow;
        NSString *selectedBSSID = (selected >= 0 && (NSUInteger)selected < self.rows.count) ? self.rows[(NSUInteger)selected].bssid : nil;
        self.rows = sorted;
        [self.table reloadData];
        if (selectedBSSID) {
            for (NSUInteger i = 0; i < sorted.count; i++) {
                if (SameBSSID(sorted[i].bssid, selectedBSSID)) {
                    [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
                    break;
                }
            }
        }
    });
}

#pragma mark - Scan

// One scan for the access points of `ssid`, merged into the list. A single scan returns
// only some of them, so the list is built up over several scans.
- (void)scanOnceFor:(NSString *)ssid {
    NSSet<CWNetwork *> *nets = [self.iface scanForNetworksWithName:ssid error:nil];
    NSDate *now = [NSDate date];
    @synchronized (self.found) {
        if (![ssid isEqualToString:self.listedSSID]) {
            [self.found removeAllObjects];
            [self.seenAt removeAllObjects];
            self.listedSSID = ssid;
        }
        for (CWNetwork *n in nets) {
            if (n.bssid.length == 0) continue;
            NSString *key = n.bssid.lowercaseString;
            self.found[key] = n;
            self.seenAt[key] = now;
        }
    }
    [self reloadRows];
}

- (void)rescan:(id)sender {
    if (self.scanning || self.watching) return;
    self.scanning = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *ssid = self.iface.ssid;
        if (ssid.length == 0) {
            [self showStatus:@"Not connected to a Wi-Fi network (or macOS is hiding its name). "
                             @"Connect to the network first, then click Rescan."];
            self.scanning = NO;
            return;
        }
        const int passes = 2;
        for (int pass = 1; pass <= passes; pass++) {
            [self showStatus:[NSString stringWithFormat:
                @"Scanning for access points of “%@” (pass %d of %d, about 12 seconds in total)…", ssid, pass, passes]];
            [self scanOnceFor:ssid];
            if (pass < passes) sleep(kSecondsBetweenScans);
        }
        NSUInteger count;
        @synchronized (self.found) { count = self.found.count; }
        if (count == 0) {
            [self showStatus:@"No access points found. If Location permission was just granted, click Rescan."];
        } else {
            [self showStatus:[NSString stringWithFormat:
                @"%lu access points for “%@” so far. Scans miss some; Rescan adds more. Select the one you want and click "
                @"“Switch to selected when it is strongest”, then move towards it. macOS always joins the strongest "
                @"access point, so the switch can only happen where your target leads.",
                (unsigned long)count, ssid]];
        }
        self.scanning = NO;
    });
}

#pragma mark - Switch when strongest

- (void)toggleWatch:(id)sender {
    if (self.watching) {
        self.watching = NO;
        [self refreshButtons];
        [self showStatus:@"Stopped. Nothing was changed."];
        return;
    }
    NSInteger row = self.table.selectedRow;
    if (row < 0 || (NSUInteger)row >= self.rows.count) {
        [self showStatus:@"Select an access point in the list first."];
        return;
    }
    CWNetwork *target = self.rows[(NSUInteger)row];
    if (SameBSSID(self.iface.bssid, target.bssid)) {
        [self showStatus:@"You are already connected to that access point."];
        return;
    }
    NSString *ssid = self.iface.ssid ?: self.listedSSID;
    if (ssid.length == 0) {
        [self showStatus:@"Not connected to a Wi-Fi network. Connect first."];
        return;
    }
    self.watching = YES;
    [self refreshButtons];
    NSString *targetBSSID = target.bssid;
    long targetChannel = (long)target.wlanChannel.channelNumber;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self watchTarget:targetBSSID channel:targetChannel ssid:ssid];
        self.watching = NO;
        [self refreshButtons];
    });
}

// The newest trusted signal reading for `bssid`, or 0 if there is none.
- (NSInteger)readingFor:(NSString *)bssid {
    @synchronized (self.found) {
        NSString *key = bssid.lowercaseString;
        NSDate *when = self.seenAt[key];
        if (!when || -when.timeIntervalSinceNow > kReadingMaxAge) return 0;
        return self.found[key].rssiValue;
    }
}

// The strongest access point other than the target, from trusted readings. For the one
// the Mac is connected to, the live link signal is used: it is more exact than a scan.
- (NSInteger)strongestOtherThan:(NSString *)targetBSSID channel:(long *)channelOut {
    NSInteger best = 0;
    long bestChannel = 0;
    NSString *current = self.iface.bssid;
    @synchronized (self.found) {
        for (NSString *key in self.found) {
            CWNetwork *n = self.found[key];
            if (SameBSSID(n.bssid, targetBSSID)) continue;
            NSInteger rssi = 0;
            if (SameBSSID(n.bssid, current)) {
                rssi = self.iface.rssiValue;
            } else {
                NSDate *when = self.seenAt[key];
                if (when && -when.timeIntervalSinceNow <= kReadingMaxAge) rssi = n.rssiValue;
            }
            if (rssi != 0 && (best == 0 || rssi > best)) {
                best = rssi;
                bestChannel = (long)n.wlanChannel.channelNumber;
            }
        }
    }
    if (channelOut) *channelOut = bestChannel;
    return best;
}

- (void)setWiFiPower:(BOOL)on {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/networksetup"];
    task.arguments = @[@"-setairportpower", self.iface.interfaceName ?: @"en0", on ? @"on" : @"off"];
    task.standardOutput = [NSPipe pipe];
    task.standardError = [NSPipe pipe];
    if ([task launchAndReturnError:nil]) [task waitUntilExit];
}

// Sleeps in one-second steps so that Stop takes effect quickly. Returns NO if stopped.
- (BOOL)waitSeconds:(unsigned int)seconds {
    for (unsigned int i = 0; i < seconds; i++) {
        if (!self.watching) return NO;
        sleep(1);
    }
    return self.watching;
}

- (void)watchTarget:(NSString *)targetBSSID channel:(long)targetChannel ssid:(NSString *)ssid {
    int leadStreak = 0;
    int switches = 0;
    while (self.watching) {
        if (SameBSSID(self.iface.bssid, targetBSSID)) {
            [self showStatus:[NSString stringWithFormat:
                @"Connected to %@ on channel %ld, link rate %.0f Mbps. The Mac stays on it until the signal gets really "
                @"weak, so you can go back to your desk. After sleep macOS chooses again; repeat this then.",
                targetBSSID, (long)self.iface.wlanChannel.channelNumber, self.iface.transmitRate]];
            [self reloadRows];
            return;
        }

        [self scanOnceFor:ssid];
        NSInteger target = [self readingFor:targetBSSID];
        long otherChannel = 0;
        NSInteger other = [self strongestOtherThan:targetBSSID channel:&otherChannel];

        if (target == 0) {
            leadStreak = 0;
            [self showStatus:[NSString stringWithFormat:
                @"Watching %@ (channel %ld): not seen in the last scans. Move closer to it. Next scan in %u seconds.",
                targetBSSID, targetChannel, kSecondsBetweenScans]];
        } else if (other == 0 || target >= other + kLeadNeeded) {
            leadStreak++;
            if (leadStreak < 2) {
                [self showStatus:[NSString stringWithFormat:
                    @"Target %ld dBm, strongest other %ld dBm (channel %ld). The target leads; stay where you are, "
                    @"checking once more in %u seconds.", (long)target, (long)other, otherChannel, kSecondsBetweenScans]];
            }
        } else {
            leadStreak = 0;
            [self showStatus:[NSString stringWithFormat:
                @"Target %ld dBm, strongest other %ld dBm (channel %ld). The target needs to lead by %ld dB; it is %ld dB "
                @"short. Move towards the target or turn the Mac. Next scan in %u seconds.",
                (long)target, (long)other, otherChannel, (long)kLeadNeeded,
                (long)(other + kLeadNeeded - target), kSecondsBetweenScans]];
        }

        if (leadStreak >= 2) {
            leadStreak = 0;
            switches++;
            [self showStatus:[NSString stringWithFormat:
                @"The target leads (%ld against %ld dBm). Switching Wi-Fi off and on so macOS reconnects to it… "
                @"Keep the Mac where it is.", (long)target, (long)other]];
            [self setWiFiPower:NO];
            sleep(2);
            [self setWiFiPower:YES];
            // Wait for macOS to reconnect by itself.
            for (int i = 0; i < 25 && self.iface.bssid.length == 0; i++) sleep(1);
            sleep(2);
            if (SameBSSID(self.iface.bssid, targetBSSID)) continue; // reported at the top of the loop
            [self showStatus:[NSString stringWithFormat:
                @"macOS reconnected to channel %ld instead (attempt %d). Still watching; get the target a bit stronger "
                @"than now.", (long)self.iface.wlanChannel.channelNumber, switches]];
            [self reloadRows];
            if (![self waitSeconds:kSecondsBetweenScans]) return;
            continue;
        }
        if (![self waitSeconds:kSecondsBetweenScans]) return;
    }
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        AppDelegate *delegate = [AppDelegate new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
