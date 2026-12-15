#!/bin/sh
# Exercise the bridge's pattern expansion and both Metal kernels without title data.
set -eu
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/check"; rmdir "$tmp"' EXIT
{
    cat <<'OBJC'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
typedef uint64_t u64;
static id<MTLDevice> device;
OBJC
    sed -n '/^static const char \*CLEAR_UAV_SOURCE =/,/^    ".*";$/p
            /^struct clear_uav_args {/,/^\/\/ K_CLEAR_RECT:/p' tools/macos/metal-bridge.sh
    cat <<'OBJC'
int main(void) {
    @autoreleasepool {
        device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLComputePipelineState> scalar = clear_uav_pipeline(0);
        int enabled = atoi(getenv("WINMAC_METAL_VECTOR_CLEAR"));
        assert(queue && scalar && !!clear_u32x4 == enabled);
        const uint32_t pattern[] = { 0x80000000, 0x7fc00001, 0xffffffff, 42 };
        const uint32_t lengths[] = { 16, 16380, 16384, 16385, 16386, 16387, 16388, 262144 };
        id<MTLBuffer> buf = [device newBufferWithLength:1048704 options:MTLResourceStorageModeShared];
        assert(buf);
        unsigned checked = 0, fast = 0;
        for (unsigned ch = 1; ch <= 4; ch++)
        for (unsigned offset = 16; offset <= 28; offset += 4)
        for (unsigned k = 0; k < sizeof(lengths)/sizeof(lengths[0]); k++) {
            unsigned n = lengths[k];
            struct clear_uav_args a = { .w = n, .channels = ch };
            memcpy(a.v, pattern, sizeof(pattern));
            int use = clear_u32x4 && vector_clear_pattern(&a, offset);
            assert(use == (enabled && offset == 16 && ch != 3 && n >= 16384 && n % 4 == 0));
            fast += use;
            memset(buf.contents, 0x55, buf.length);
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setComputePipelineState:use ? clear_u32x4 : scalar];
            [enc setBuffer:buf offset:offset atIndex:0];
            [enc setBytes:&a length:sizeof(a) atIndex:1];
            if (use)
                [enc dispatchThreads:MTLSizeMake(n / 4, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            else
                [enc dispatchThreadgroups:MTLSizeMake((n + 63) / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            assert(cb.status == MTLCommandBufferStatusCompleted);
            const uint32_t *words = buf.contents;
            for (unsigned i = 0; i < buf.length / 4; i++) {
                unsigned j = i - offset / 4;
                assert(words[i] == (j < n ? pattern[j % ch] : 0x55555555));
            }
            checked++;
        }
        printf("%u clears passed (%u vector)\n", checked, fast);
    }
}
OBJC
} | /usr/bin/clang -O2 -fobjc-arc -x objective-c - -framework Foundation -framework Metal -o "$tmp/check"
WINMAC_METAL_VECTOR_CLEAR=0 "$tmp/check"
WINMAC_METAL_VECTOR_CLEAR=1 "$tmp/check"
