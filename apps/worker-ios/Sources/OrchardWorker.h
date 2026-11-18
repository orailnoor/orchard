#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// llama.cpp RPC server on this device's Metal GPU. The Mac's llama-server
/// connects to it with `--rpc <ip>:<port>` and runs some of the model's layers
/// here. Adapted from PrivateLM's LlamaClusterWorker.
@interface OrchardWorker : NSObject

/// Starts the RPC server on 0.0.0.0:port. Returns an error message, or nil.
+ (nullable NSString *)startOnPort:(int)port threads:(int)threads cacheDir:(NSString *)cacheDir;
+ (BOOL)isRunning;
+ (nullable NSString *)lastError;
/// IP of the connected master, if any.
+ (nullable NSString *)connectedPeer;
/// Name of the compute device the server runs on (e.g. "MTL0").
+ (NSString *)deviceName;
/// Memory this process may still allocate before iOS kills it.
+ (long)availableMemoryMb;
/// Metal's recommendedMaxWorkingSetSize for the worker's GPU.
+ (long)metalWorkingSetMb;
/// This process's physical footprint (≈ the layers the master put here).
+ (long)footprintMb;
/// Measured CPU read bandwidth in GB/s (the planner weights layers by it).
+ (double)memoryBandwidthWithThreads:(int)threads;

@end

NS_ASSUME_NONNULL_END
