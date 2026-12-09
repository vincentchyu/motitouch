#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 桥接给 Swift 层的扁平触控点结构
typedef struct {
    int32_t identifier;
    float x;
    float y;
    float size;
    float density;
    int32_t state;
} MTBridgeTouch;

/// 多指触控帧回调块（运行在底层 Multitouch 回调线程，严禁同步阻塞）
typedef void (^MTFrameHandler)(uint64_t deviceID, double timestamp, const MTBridgeTouch * _Nullable touches, int32_t count);

/// MultitouchSupport.framework 动态加载与设备生命周期桥接器
@interface MultitouchBridge : NSObject

/// 私有框架是否可用且符号解析成功
@property (nonatomic, readonly) BOOL isAvailable;

/// 当前是否已挂载至少一台触控设备
@property (nonatomic, readonly) BOOL isRunning;

/// 当前挂载的触控设备数量
@property (nonatomic, readonly) NSInteger connectedDeviceCount;

+ (instancetype)shared;

/// 启动触控帧监听
- (BOOL)startWithHandler:(MTFrameHandler)handler;

/// 停止触控帧监听并释放设备引用
- (void)stop;

/// 休眠唤醒或外设热插拔后先释放再重新绑定设备
- (BOOL)reloadDevices;

@end

NS_ASSUME_NONNULL_END
