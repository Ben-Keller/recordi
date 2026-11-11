#ifndef RECORDI_CAPTURE_BUFFER_H
#define RECORDI_CAPTURE_BUFFER_H
#include <CoreAudio/CoreAudio.h>
#include <stdint.h>
typedef struct RecordiCaptureBuffer RecordiCaptureBuffer;
// One producer (device IOProc), one consumer (processing queue). Never reset while active.
RecordiCaptureBuffer *recordi_capture_create(uint32_t slots, uint32_t maxFrames, uint32_t planes, uint32_t channelsPerPlane, uint32_t bytesPerFrame);
void recordi_capture_destroy(RecordiCaptureBuffer *buffer);
OSStatus recordi_capture_callback(AudioDeviceID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *context);
AudioDeviceIOProc recordi_capture_io_proc(void);
void recordi_capture_push(RecordiCaptureBuffer *buffer, const AudioBufferList *input, uint64_t hostTime);
uint32_t recordi_capture_peek(RecordiCaptureBuffer *buffer, uint64_t *hostTime);
int recordi_capture_pop(RecordiCaptureBuffer *buffer, AudioBufferList *output);
int recordi_capture_fault(RecordiCaptureBuffer *buffer);
uint64_t recordi_capture_callbacks(RecordiCaptureBuffer *buffer);
uint64_t recordi_capture_max_ticks(RecordiCaptureBuffer *buffer);
uint32_t recordi_capture_high_water(RecordiCaptureBuffer *buffer);
uint64_t recordi_capture_dropped_frames(RecordiCaptureBuffer *buffer);
#endif
