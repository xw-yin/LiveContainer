//
//  XPCClient.m
//  AltStore
//
//  Created by s s on 2025/7/20.
//  Copyright © 2025 SideStore. All rights reserved.
//
#include "XPCServer.h"
#include "../LiveContainer/utils.h"
#import "../LiveContainer/Localization.h"
#include "../LiveContainer/LCSharedUtils.h"
@import UIKit;

@interface SideStoreClient(Swift)
- (void)performRefreshForRealWithIdentifier:(NSString*)identifier
                            mangledTypeName:(NSString*)mangledTypeName
                                     server:(id <RefreshServer> _Nonnull)server;

@end

static LiveProcessSideStoreHandler* handler = nil;
void installSideStoreHooks(void);

@implementation SideStoreClient

+ (SideStoreClient*)shared {
    static SideStoreClient* sharedClient = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedClient = [SideStoreClient new];
    });

    return sharedClient;
}

+ (void)load {
    if(!NSUserDefaults.isSideStore) return;
    
    installSideStoreHooks();
    
    if(!NSUserDefaults.isLiveProcess) return;
    
    handler = [PrivClass(LiveProcessSideStoreHandler) shared];
    installSideStoreNotificationHooks();
    handler.connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(RefreshClient)];
    handler.connection.exportedObject = SideStoreClient.shared;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appDidFinishLaunching:)
                                                 name:UIApplicationDidFinishLaunchingNotification
                                               object:nil];
}

// Implement the callback method
+ (void)appDidFinishLaunching:(NSNotification *)notification {
    NSDictionary *launchOptions = notification.userInfo;
    [handler.server finishedLaunching];
}

- (void) relaunchLC {
    [LCSharedUtils launchToGuestAppWithClassicMode:0];
}

- (void)refreshAllAppsWithIdentifier:(NSString*)identifier mangledTypeName:(NSString *)mangledTypeName {
    if(!handler) {
        return;
    }
    Class refreshService = NSClassFromString(@"SideStoreRefreshService");
    SEL selector = NSSelectorFromString(@"performRefreshWithServer:");
    if (refreshService == Nil || ![refreshService respondsToSelector:selector]) {
        [handler.server finish:@"The embedded SideStore refresh service is unavailable.".loc];
        return;
    }

    typedef void (*DirectRefreshIMP)(id, SEL, id<RefreshServer>);
    DirectRefreshIMP refresh = (DirectRefreshIMP)[refreshService methodForSelector:selector];
    refresh(refreshService, selector, handler.server);
}

- (void)performAutomaticRefresh {
    if(!handler) {
        return;
    }
    Class refreshService = NSClassFromString(@"SideStoreRefreshService");
    SEL selector = NSSelectorFromString(@"performAutomaticRefreshWithServer:");
    if (refreshService == Nil || ![refreshService respondsToSelector:selector]) {
        [handler.server finish:@"The embedded SideStore refresh service is unavailable.".loc];
        return;
    }

    typedef void (*DirectRefreshIMP)(id, SEL, id<RefreshServer>);
    DirectRefreshIMP refresh = (DirectRefreshIMP)[refreshService methodForSelector:selector];
    refresh(refreshService, selector, handler.server);
}

@end
