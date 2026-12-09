#import "MultitouchBridge.h"
#import <dlfcn.h>

// MARK: - MultitouchSupport.framework 私有数据结构声明（arm64 macOS 15 兼容）

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

typedef struct {
    int32_t frame;
    double timestamp;
    int32_t identifier;
    int32_t state;
    int32_t fingerID;
    int32_t handID;
    MTVector normalizedVector;
    float size;
    int32_t zero1;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absoluteVector;
    int32_t zero2;
    int32_t zero3;
    float density;
} MTTouch;

typedef void *MTDeviceRef;
typedef int (*MTContactCallbackFunction)(MTDeviceRef device, MTTouch *data, int32_t nFingers, double timestamp, int32_t frame);

typedef CFArrayRef (*MTDeviceCreateListFn)(void);
typedef void (*MTRegisterContactFrameCallbackFn)(MTDeviceRef device, MTContactCallbackFunction callback);
typedef void (*MTUnregisterContactFrameCallbackFn)(MTDeviceRef device, MTContactCallbackFunction callback);
typedef void (*MTDeviceStartFn)(MTDeviceRef device, int32_t mode);
typedef void (*MTDeviceStopFn)(MTDeviceRef device);

static MultitouchBridge * __weak gActiveBridge = nil;

@interface MultitouchBridge () {
    void *_frameworkHandle;
    MTDeviceCreateListFn _createListFn;
    MTRegisterContactFrameCallbackFn _registerCallbackFn;
    MTUnregisterContactFrameCallbackFn _unregisterCallbackFn;
    MTDeviceStartFn _deviceStartFn;
    MTDeviceStopFn _deviceStopFn;

    NSMutableArray<NSValue *> *_activeDevices;
    BOOL _isRunning;
}
@property (atomic, copy, nullable) MTFrameHandler frameHandler;
- (void)handleRawTouches:(MTTouch *)data count:(int32_t)nFingers timestamp:(double)timestamp deviceID:(uint64_t)deviceID;
@end

static int MTGlobalContactCallback(MTDeviceRef device, MTTouch *data, int32_t nFingers, double timestamp, int32_t frame) {
    (void)frame;
    MultitouchBridge *bridge = gActiveBridge;
    if (bridge != nil) {
        uint64_t deviceID = (uint64_t)(uintptr_t)device;
        [bridge handleRawTouches:data count:nFingers timestamp:timestamp deviceID:deviceID];
    }
    return 0;
}

@implementation MultitouchBridge

+ (instancetype)shared {
    static MultitouchBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[MultitouchBridge alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _activeDevices = [NSMutableArray array];
        [self loadPrivateFramework];
    }
    return self;
}

- (void)dealloc {
    [self stop];
    if (_frameworkHandle != NULL) {
        dlclose(_frameworkHandle);
        _frameworkHandle = NULL;
    }
}

- (BOOL)isAvailable {
    return _createListFn != NULL
        && _registerCallbackFn != NULL
        && _deviceStartFn != NULL
        && _deviceStopFn != NULL;
}

- (BOOL)isRunning {
    @synchronized (self) {
        return _isRunning;
    }
}

- (NSInteger)connectedDeviceCount {
    @synchronized (self) {
        return (NSInteger)_activeDevices.count;
    }
}

- (void)loadPrivateFramework {
    const char *path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport";
    _frameworkHandle = dlopen(path, RTLD_LAZY);
    if (_frameworkHandle == NULL) {
        return;
    }
    _createListFn = (MTDeviceCreateListFn)dlsym(_frameworkHandle, "MTDeviceCreateList");
    _registerCallbackFn = (MTRegisterContactFrameCallbackFn)dlsym(_frameworkHandle, "MTRegisterContactFrameCallback");
    _unregisterCallbackFn = (MTUnregisterContactFrameCallbackFn)dlsym(_frameworkHandle, "MTUnregisterContactFrameCallback");
    _deviceStartFn = (MTDeviceStartFn)dlsym(_frameworkHandle, "MTDeviceStart");
    _deviceStopFn = (MTDeviceStopFn)dlsym(_frameworkHandle, "MTDeviceStop");
}

- (BOOL)startWithHandler:(MTFrameHandler)handler {
    @synchronized (self) {
        if (!self.isAvailable) {
            return NO;
        }
        [self stopLocked];
        self.frameHandler = handler;
        gActiveBridge = self;
        return [self bindDevicesLocked];
    }
}

- (void)stop {
    @synchronized (self) {
        [self stopLocked];
        self.frameHandler = nil;
    }
}

- (BOOL)reloadDevices {
    @synchronized (self) {
        if (!self.isAvailable || self.frameHandler == nil) {
            return NO;
        }
        [self stopLocked];
        return [self bindDevicesLocked];
    }
}

- (BOOL)bindDevicesLocked {
    CFArrayRef deviceList = _createListFn();
    if (deviceList == NULL) {
        _isRunning = NO;
        return NO;
    }

    CFIndex count = CFArrayGetCount(deviceList);
    for (CFIndex i = 0; i < count; i++) {
        MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(deviceList, i);
        if (device == NULL) {
            continue;
        }
        CFRetain(device);
        _registerCallbackFn(device, MTGlobalContactCallback);
        _deviceStartFn(device, 0);
        [_activeDevices addObject:[NSValue valueWithPointer:device]];
    }
    CFRelease(deviceList);
    _isRunning = (_activeDevices.count > 0);
    return _isRunning;
}

- (void)stopLocked {
    for (NSValue *value in _activeDevices) {
        MTDeviceRef device = (MTDeviceRef)value.pointerValue;
        if (device == NULL) {
            continue;
        }
        if (_unregisterCallbackFn != NULL) {
            _unregisterCallbackFn(device, MTGlobalContactCallback);
        }
        _deviceStopFn(device);
        CFRelease(device);
    }
    [_activeDevices removeAllObjects];
    _isRunning = NO;
}

- (void)handleRawTouches:(MTTouch *)data count:(int32_t)nFingers timestamp:(double)timestamp deviceID:(uint64_t)deviceID {
    MTFrameHandler handler = self.frameHandler;
    if (handler == nil) {
        return;
    }
    if (data == NULL || nFingers <= 0) {
        handler(deviceID, timestamp, NULL, 0);
        return;
    }

    int32_t safeCount = nFingers > 16 ? 16 : nFingers;
    MTBridgeTouch stackBuffer[16];
    for (int32_t i = 0; i < safeCount; i++) {
        stackBuffer[i].identifier = data[i].identifier;
        stackBuffer[i].x = data[i].normalizedVector.position.x;
        stackBuffer[i].y = data[i].normalizedVector.position.y;
        stackBuffer[i].size = data[i].size;
        stackBuffer[i].density = data[i].density;
        stackBuffer[i].state = data[i].state;
    }
    handler(deviceID, timestamp, stackBuffer, safeCount);
}

@end
