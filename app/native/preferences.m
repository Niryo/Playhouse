// Preserve the installed application's preferences domain and suite names.
// Only requested keys cross this boundary. Other preferences can hold non-JSON data.
#import <Foundation/Foundation.h>
#include <node_api.h>
#import <ServiceManagement/ServiceManagement.h>

static NSString *string(napi_env env, napi_value input) {
    size_t length;
    if (napi_get_value_string_utf8(env, input, NULL, 0, &length) != napi_ok) return nil;
    NSMutableData *bytes = [NSMutableData dataWithLength:length + 1];
    if (napi_get_value_string_utf8(env, input, bytes.mutableBytes, length + 1, NULL) != napi_ok) return nil;
    return [[NSString alloc] initWithBytes:bytes.bytes length:length encoding:NSUTF8StringEncoding];
}

static napi_value preferences(napi_env env, napi_callback_info info) {
    @autoreleasepool {
        napi_value args[2], result;
        size_t count = 2;
        if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok || count != 2) return NULL;
        NSString *suite = string(env, args[0]);
        NSData *input = [string(env, args[1]) dataUsingEncoding:NSUTF8StringEncoding];
        id request = input ? [NSJSONSerialization JSONObjectWithData:input options:0 error:nil] : nil;
        if (!suite.length || ![request isKindOfClass:NSDictionary.class]) {
            napi_throw_error(env, NULL, "Invalid preferences request");
            return NULL;
        }
        // initWithSuiteName: rejects the current application's own domain.
        NSUserDefaults *defaults = [suite isEqualToString:NSBundle.mainBundle.bundleIdentifier]
            ? NSUserDefaults.standardUserDefaults : [[NSUserDefaults alloc] initWithSuiteName:suite];
        for (NSString *key in request[@"set"]) {
            id value = request[@"set"][key];
            if (value == NSNull.null) [defaults removeObjectForKey:key];
            else if ([NSPropertyListSerialization propertyList:value isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
                [defaults setObject:value forKey:key];
            } else {
                napi_throw_error(env, NULL, "Unsupported preference value");
                return NULL;
            }
        }
        // The preferences service can briefly refuse a flush during suite
        // turnover. Retry the flush alone, without repeating writes or actions.
        BOOL synchronized = [defaults synchronize];
        for (int retry = 0; !synchronized && retry < 2; ++retry) {
            synchronized = [defaults synchronize];
        }
        if (!synchronized) {
            napi_throw_error(env, NULL, "Could not synchronize preferences");
            return NULL;
        }
        NSMutableDictionary *values = [NSMutableDictionary dictionary];
        if (request[@"scheduler"]) {
            if (@available(macOS 13.0, *)) {
                NSString *label = [NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@".scheduler.plist"];
                SMAppService *agent = [SMAppService agentServiceWithPlistName:label];
                NSError *error = nil;
                if ([request[@"scheduler"] isEqual:@"enable"] && agent.status == SMAppServiceStatusNotRegistered)
                    [agent registerAndReturnError:&error];
                if ([request[@"scheduler"] isEqual:@"disable"] && (agent.status == SMAppServiceStatusEnabled || agent.status == SMAppServiceStatusRequiresApproval))
                    [agent unregisterAndReturnError:&error];
                if (error) values[@"error"] = error.localizedDescription;
                switch (agent.status) {
                    case SMAppServiceStatusEnabled: values[@"status"] = @"enabled"; break;
                    case SMAppServiceStatusRequiresApproval: values[@"status"] = @"requiresApproval"; break;
                    case SMAppServiceStatusNotRegistered: values[@"status"] = @"notRegistered"; break;
                    default: values[@"status"] = @"unavailable";
                }
            }
        }
        if ([request[@"taskKeys"] boolValue]) {
            NSMutableArray *keys = [NSMutableArray array];
            for (NSString *key in [defaults persistentDomainForName:suite]) {
                if ([key hasPrefix:@"conversationMode."] || [key hasPrefix:@"playhouse.codex.goal-generation."]) [keys addObject:key];
            }
            values[@"taskKeys"] = keys;
        }
        for (NSString *key in request[@"get"]) {
            // Use the exact domain. The UserDefaults search list can return
            // a stale fallback after removing a value saved by a prior launch.
            id value = CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key,
                (__bridge CFStringRef)suite, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
            if (value && [NSJSONSerialization isValidJSONObject:@[value]]) values[key] = value;
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:values options:0 error:nil];
        if (!data || napi_create_string_utf8(env, data.bytes, data.length, &result) != napi_ok) return NULL;
        return result;
    }
}

NAPI_MODULE_INIT() {
    napi_value fn;
    if (napi_create_function(env, "preferences", NAPI_AUTO_LENGTH, preferences, NULL, &fn) != napi_ok) return NULL;
    return fn;
}
