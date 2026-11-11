#include "CaptureBuffer.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <mach/mach_time.h>
struct RecordiCaptureBuffer {
    uint32_t slots, maxFrames, planes, channels, bytesPerFrame;
    size_t planeBytes, slotBytes;
    unsigned char *data;
    uint64_t *times;
    uint32_t *frames;
    _Atomic uint64_t write, read, callbacks, maxTicks, droppedFrames;
    _Atomic uint32_t highWater;
    _Atomic int fault;
};
RecordiCaptureBuffer *recordi_capture_create(uint32_t slots, uint32_t maxFrames, uint32_t planes, uint32_t channels, uint32_t bytesPerFrame) {
    if (slots < 2 || slots > 1024 || !maxFrames || maxFrames > 32768 || !planes || planes > 64 || !channels || channels > 64 || !bytesPerFrame || bytesPerFrame > 512) return NULL;
    size_t planeBytes = (size_t)maxFrames * bytesPerFrame, slotBytes = planeBytes * planes;
    if (slotBytes * slots > 64 * 1024 * 1024) return NULL;
    RecordiCaptureBuffer *b = calloc(1, sizeof(*b));
    if (!b) return NULL;
    atomic_init(&b->droppedFrames, 0); atomic_init(&b->write, 0); atomic_init(&b->read, 0); atomic_init(&b->callbacks, 0); atomic_init(&b->maxTicks, 0); atomic_init(&b->highWater, 0); atomic_init(&b->fault, 0);
    if (!atomic_is_lock_free(&b->write) || !atomic_is_lock_free(&b->fault) || !atomic_is_lock_free(&b->highWater)) { free(b); return NULL; }
    b->slots=slots; b->maxFrames=maxFrames; b->planes=planes; b->channels=channels; b->bytesPerFrame=bytesPerFrame; b->planeBytes=planeBytes; b->slotBytes=slotBytes;
    b->data=malloc(slotBytes*slots); b->times=calloc(slots,sizeof(uint64_t)); b->frames=calloc(slots,sizeof(uint32_t));
    if (!b->data || !b->times || !b->frames) { recordi_capture_destroy(b); return NULL; }
    // Fault in pages before the device starts, rather than on the audio thread.
    for (size_t i=0; i<slotBytes*slots; i+=4096) ((volatile unsigned char *)b->data)[i]=0;
    return b;
}
void recordi_capture_destroy(RecordiCaptureBuffer *b) { if (b) { free(b->data); free(b->times); free(b->frames); free(b); } }
void recordi_capture_push(RecordiCaptureBuffer *b, const AudioBufferList *input, uint64_t time) {
    if (atomic_load_explicit(&b->fault,memory_order_relaxed)) return;
    if (!input || !input->mNumberBuffers) return; // Idle device: no payload to capture.
    if (input->mNumberBuffers != b->planes) { atomic_store(&b->fault,2); return; }
    uint32_t bytes=input->mBuffers[0].mDataByteSize;
    if (!bytes) return; // An idle tap can supply an empty buffer.
    if (bytes % b->bytesPerFrame || bytes/b->bytesPerFrame > b->maxFrames) { atomic_store(&b->fault,2); return; }
    for (uint32_t p=0;p<b->planes;p++) {
        if (!input->mBuffers[p].mData || input->mBuffers[p].mDataByteSize != bytes || input->mBuffers[p].mNumberChannels != b->channels) { atomic_store(&b->fault,2); return; }
    }
    uint64_t w=atomic_load_explicit(&b->write,memory_order_relaxed), r=atomic_load_explicit(&b->read,memory_order_acquire);
    // Drop only the incoming payload; never overwrite unread data or latch a fatal fault.
    // Host timestamps preserve the gap when the consumer catches up.
    if (w-r >= b->slots) { atomic_fetch_add_explicit(&b->droppedFrames, bytes/b->bytesPerFrame, memory_order_relaxed); return; }
    uint32_t slot=(uint32_t)(w % b->slots);
    for (uint32_t p=0;p<b->planes;p++) memcpy(b->data+slot*b->slotBytes+p*b->planeBytes,input->mBuffers[p].mData,bytes);
    b->times[slot]=time; b->frames[slot]=bytes/b->bytesPerFrame;
    atomic_store_explicit(&b->write,w+1,memory_order_release);
    uint32_t depth=(uint32_t)(w+1-r);
    if (depth > atomic_load_explicit(&b->highWater,memory_order_relaxed)) atomic_store_explicit(&b->highWater,depth,memory_order_relaxed);
}
OSStatus recordi_capture_callback(AudioDeviceID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *time, AudioBufferList *output, const AudioTimeStamp *outputTime, void *context) {
    RecordiCaptureBuffer *b=context;
    uint64_t start=mach_absolute_time();
    if (input && input->mNumberBuffers && input->mBuffers[0].mDataByteSize) {
        if (time && (time->mFlags & kAudioTimeStampHostTimeValid)) recordi_capture_push(b,input,time->mHostTime);
        else atomic_store(&b->fault,3);
    }
    uint64_t elapsed=mach_absolute_time()-start;
    if (elapsed > atomic_load_explicit(&b->maxTicks,memory_order_relaxed)) atomic_store_explicit(&b->maxTicks,elapsed,memory_order_relaxed);
    atomic_fetch_add_explicit(&b->callbacks,1,memory_order_relaxed);
    return noErr;
}
AudioDeviceIOProc recordi_capture_io_proc(void) { return recordi_capture_callback; }
uint32_t recordi_capture_peek(RecordiCaptureBuffer *b, uint64_t *time) {
    uint64_t r=atomic_load_explicit(&b->read,memory_order_relaxed);
    if (r == atomic_load_explicit(&b->write,memory_order_acquire)) return 0;
    *time=b->times[r % b->slots]; return b->frames[r % b->slots];
}
int recordi_capture_pop(RecordiCaptureBuffer *b, AudioBufferList *output) {
    uint64_t time, r=atomic_load_explicit(&b->read,memory_order_relaxed);
    uint32_t frames=recordi_capture_peek(b,&time); if (!frames) return 0;
    uint32_t bytes=frames*b->bytesPerFrame;
    if (output->mNumberBuffers != b->planes) return 0;
    for (uint32_t p=0;p<b->planes;p++) if (!output->mBuffers[p].mData || output->mBuffers[p].mDataByteSize < bytes) return 0;
    for (uint32_t p=0;p<b->planes;p++) { memcpy(output->mBuffers[p].mData,b->data+(r%b->slots)*b->slotBytes+p*b->planeBytes,bytes); output->mBuffers[p].mDataByteSize=bytes; }
    atomic_store_explicit(&b->read,r+1,memory_order_release); return 1;
}
int recordi_capture_fault(RecordiCaptureBuffer *b) { return atomic_load(&b->fault); }
uint64_t recordi_capture_callbacks(RecordiCaptureBuffer *b) { return atomic_load(&b->callbacks); }
uint64_t recordi_capture_max_ticks(RecordiCaptureBuffer *b) { return atomic_load(&b->maxTicks); }
uint32_t recordi_capture_high_water(RecordiCaptureBuffer *b) { return atomic_load(&b->highWater); }

uint64_t recordi_capture_dropped_frames(RecordiCaptureBuffer *b) { return atomic_load(&b->droppedFrames); }
