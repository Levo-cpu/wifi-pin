// WiFiPin: join one specific access point (BSSID) of the Wi-Fi network you are on.
//
// macOS picks the access point itself and offers no setting to choose one. This app
// lists every access point of the current network and joins the one you select, using
// an undocumented CoreWLAN call that carries a "force this BSSID" flag.

#import <Cocoa/Cocoa.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreWLAN/CoreWLAN.h>

// Undocumented. Present in CoreWLAN on macOS 27; may change or disappear.
@interface CWInterface (WiFiPinPrivate)
- (BOOL)associateToNetwork:(CWNetwork *)network
                  password:(NSString *)password
                forceBSSID:(BOOL)forceBSSID
                  remember:(BOOL)remember
                     error:(NSError **)error;
@end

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

@interface AppDelegate : NSObject <NSApplicationDelegate, CLLocationManagerDelegate,
                                   NSTableViewDataSource, NSTableViewDelegate>
@property NSWindow *window;
@property NSTableView *table;
@property NSTextField *statusLabel;
@property NSSecureTextField *passwordField;
@property NSButton *joinButton;
@property NSButton *rescanButton;
@property CLLocationManager *locationManager;
@property CWInterface *iface;
@property NSMutableDictionary<NSString *, CWNetwork *> *found; // keyed by BSSID
@property NSArray<CWNetwork *> *rows;                          // strongest signal first
@property (nonatomic) BOOL busy;
@property BOOL scannedOnce;
@end

@implementation AppDelegate

#pragma mark - Start-up

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.iface = [[CWWiFiClient sharedWiFiClient] interface];
    self.found = [NSMutableDictionary dictionary];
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

    // An Edit menu is what makes Cmd-V work in the password field.
    NSMenuItem *editItem = [NSMenuItem new];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = editMenu;
    [bar addItem:editItem];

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
    NSRect frame = NSMakeRect(0, 0, 640, 470);
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                         NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"WiFiPin";
    self.window.minSize = NSMakeSize(560, 360);
    NSView *content = self.window.contentView;

    // Access point list.
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 130, 600, 320)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.usesAlternatingRowBackgroundColors = YES;
    self.table.allowsMultipleSelection = NO;
    [self addColumn:@"current" title:@"" width:70];
    [self addColumn:@"bssid" title:@"Access point (BSSID)" width:170];
    [self addColumn:@"channel" title:@"Channel" width:70];
    [self addColumn:@"band" title:@"Band" width:70];
    [self addColumn:@"width" title:@"Width" width:70];
    [self addColumn:@"signal" title:@"Signal" width:90];
    scroll.documentView = self.table;
    [content addSubview:scroll];

    // Password row.
    NSTextField *label = [NSTextField labelWithString:@"Wi-Fi password:"];
    label.frame = NSMakeRect(20, 92, 110, 20);
    [content addSubview:label];

    self.passwordField = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(132, 89, 250, 24)];
    self.passwordField.placeholderString = @"password of this network";
    [content addSubview:self.passwordField];

    self.rescanButton = [NSButton buttonWithTitle:@"Rescan" target:self action:@selector(rescan:)];
    self.rescanButton.frame = NSMakeRect(400, 84, 100, 32);
    self.rescanButton.autoresizingMask = NSViewMinXMargin;
    [content addSubview:self.rescanButton];

    self.joinButton = [NSButton buttonWithTitle:@"Join selected" target:self action:@selector(join:)];
    self.joinButton.frame = NSMakeRect(500, 84, 124, 32);
    self.joinButton.keyEquivalent = @"\r";
    self.joinButton.autoresizingMask = NSViewMinXMargin;
    [content addSubview:self.joinButton];

    // Status text.
    self.statusLabel = [NSTextField wrappingLabelWithString:@""];
    self.statusLabel.frame = NSMakeRect(20, 14, 600, 62);
    self.statusLabel.autoresizingMask = NSViewWidthSizable;
    self.statusLabel.textColor = NSColor.secondaryLabelColor;
    [content addSubview:self.statusLabel];

    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)showStatus:(NSString *)text {
    NSLog(@"%@", text);
    dispatch_async(dispatch_get_main_queue(), ^{ self.statusLabel.stringValue = text; });
}

- (void)setBusy:(BOOL)busy {
    _busy = busy;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.joinButton.enabled = !busy;
        self.rescanButton.enabled = !busy;
    });
}

#pragma mark - Table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)self.rows.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    CWNetwork *n = self.rows[(NSUInteger)row];
    NSString *key = column.identifier;
    if ([key isEqualToString:@"current"]) {
        NSString *mine = self.iface.bssid;
        return (mine && n.bssid && [mine caseInsensitiveCompare:n.bssid] == NSOrderedSame) ? @"connected" : @"";
    }
    if ([key isEqualToString:@"bssid"]) return n.bssid ?: @"(hidden)";
    if ([key isEqualToString:@"channel"]) return @(n.wlanChannel.channelNumber);
    if ([key isEqualToString:@"band"]) return BandName(n.wlanChannel.channelBand);
    if ([key isEqualToString:@"width"]) return WidthName(n.wlanChannel.channelWidth);
    if ([key isEqualToString:@"signal"]) return [NSString stringWithFormat:@"%ld dBm", (long)n.rssiValue];
    return @"";
}

- (void)reloadRows {
    NSArray<CWNetwork *> *sorted = [self.found.allValues sortedArrayUsingComparator:^NSComparisonResult(CWNetwork *a, CWNetwork *b) {
        if (a.rssiValue == b.rssiValue) return NSOrderedSame;
        return a.rssiValue > b.rssiValue ? NSOrderedAscending : NSOrderedDescending;
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.rows = sorted;
        [self.table reloadData];
    });
}

#pragma mark - Scan

- (void)rescan:(id)sender {
    if (self.busy) return;
    self.busy = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *ssid = self.iface.ssid;
        if (ssid.length == 0) {
            [self showStatus:@"Not connected to a Wi-Fi network (or macOS is hiding its name). "
                            @"Connect to the network first, then click Rescan."];
            self.busy = NO;
            return;
        }
        [self.found removeAllObjects];
        // One scan often misses access points, so scan a few times and merge.
        for (int pass = 1; pass <= 3; pass++) {
            [self showStatus:[NSString stringWithFormat:@"Scanning for access points of “%@” (pass %d of 3)…", ssid, pass]];
            NSError *error = nil;
            NSSet<CWNetwork *> *nets = [self.iface scanForNetworksWithName:ssid error:&error];
            for (CWNetwork *n in nets) {
                if (n.bssid.length > 0) self.found[n.bssid.lowercaseString] = n;
            }
            [self reloadRows];
            if (pass < 3) sleep(1);
        }
        if (self.found.count == 0) {
            [self showStatus:@"No access points found. If Location permission was just granted, click Rescan."];
        } else {
            [self showStatus:[NSString stringWithFormat:
                @"%lu access points for “%@”. Select one, type the Wi-Fi password and click Join selected. "
                @"Signal strength does not tell you which one is fast; try another channel and measure.",
                (unsigned long)self.found.count, ssid]];
        }
        self.busy = NO;
    });
}

#pragma mark - Join

- (void)join:(id)sender {
    if (self.busy) return;
    NSInteger row = self.table.selectedRow;
    if (row < 0 || (NSUInteger)row >= self.rows.count) {
        [self showStatus:@"Select an access point in the list first."];
        return;
    }
    CWNetwork *target = self.rows[(NSUInteger)row];
    NSString *password = self.passwordField.stringValue;
    if (password.length == 0) {
        [self showStatus:@"Type the Wi-Fi password of this network first."];
        return;
    }
    NSString *current = self.iface.bssid;
    if (current && [current caseInsensitiveCompare:target.bssid] == NSOrderedSame) {
        [self showStatus:@"You are already connected to that access point."];
        return;
    }

    self.busy = YES;
    long channel = (long)target.wlanChannel.channelNumber;
    [self showStatus:[NSString stringWithFormat:@"Joining %@ on channel %ld… Wi-Fi drops for a few seconds.", target.bssid, channel]];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL accepted = [self.iface associateToNetwork:target password:password forceBSSID:YES remember:NO error:&error];

        // The call can report an error (seen: -3912 with a timeout underneath) and the join
        // still completes a moment later. So judge by where the Mac actually ends up.
        BOOL landed = NO;
        for (int i = 0; i < 15 && !landed; i++) {
            sleep(1);
            NSString *now = self.iface.bssid;
            landed = (now && [now caseInsensitiveCompare:target.bssid] == NSOrderedSame);
        }

        if (landed) {
            sleep(2); // let the link rate settle
            [self showStatus:[NSString stringWithFormat:
                @"Connected to %@ on channel %ld, link rate %.0f Mbps. macOS may move to another access point later "
                @"(after sleep, for example); run WiFiPin again if it does.",
                target.bssid, (long)self.iface.wlanChannel.channelNumber, self.iface.transmitRate]];
        } else {
            NSString *now = self.iface.bssid;
            NSString *where = now ? [NSString stringWithFormat:@"The Mac is on %@ (channel %ld).", now,
                                     (long)self.iface.wlanChannel.channelNumber]
                                  : @"Wi-Fi is disconnected; pick the network from the Wi-Fi menu.";
            NSString *why = accepted ? @"macOS accepted the request but chose another access point."
                                     : [NSString stringWithFormat:@"macOS reported error %ld (wrong password gives -3912).",
                                        (long)error.code];
            [self showStatus:[NSString stringWithFormat:@"Could not join %@. %@ %@", target.bssid, why, where]];
        }
        [self reloadRows];
        self.busy = NO;
    });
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
