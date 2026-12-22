// Only this development process is sampled. No account, screen, or input data.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <mach/mach.h>
#import <os/proc.h>
#import <stdio.h>
#import <malloc/malloc.h>
#include "FMTextureBudget.h"

extern void FMReportTextureAllocations(void);
static dispatch_source_t sampleTimer;
static const uint64_t MiB=1048576;
static void reportMemory(void) {
    static uint64_t low=UINT64_MAX, high, maxMetal, priorFree;
    static FMRelief pressure;
    static double last;
    task_vm_info_data_t info={0};
    mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&info,&count)!=KERN_SUCCESS ||
        count<TASK_VM_INFO_REV1_COUNT) return;
    uint64_t avail=os_proc_available_memory();
    double now=NSProcessInfo.processInfo.systemUptime;
    uint64_t used=info.phys_footprint;
    uint64_t metal=MTLCreateSystemDefaultDevice().currentAllocatedSize;
    static unsigned budgetSamples;
    if(avail && budgetSamples<3) {
        fprintf(stderr,"FM27 allowance sample=%u usedKiB=%llu availableKiB=%llu approxMiB=%llu\n",
                ++budgetSamples,used/1024,avail/1024,(used+avail+MiB/2)/MiB);
    }
    if(avail && avail<low) low=avail;
    if(used>high) high=used;
    if(count>=TASK_VM_INFO_REV3_COUNT && info.ledger_phys_footprint_peak>0 &&
       (uint64_t)info.ledger_phys_footprint_peak>high) high=info.ledger_phys_footprint_peak;
    if(metal>maxMetal) maxMetal=metal;
    unsigned action=FMPressureAction(&pressure,avail/MiB,now);
    BOOL spike=avail && avail<1280*MiB && priorFree>avail+96*MiB;
    if(action || spike || now-last>0.93) {
        last=now;
        priorFree=avail;
        fprintf(stderr,"SHIM memory MiB used=%llu free=%llu metal=%llu peak=%llu minFree=%llu peakMetal=%llu\n",
            used/MiB,avail/MiB,metal/MiB,high/MiB,low==UINT64_MAX?0:low/MiB,maxMetal/MiB);
        FMReportTextureAllocations();
    }
    if(action) {
        size_t reclaimed=malloc_zone_pressure_relief(NULL,action==1?128*MiB:0);
        fprintf(stderr,"FM27 allocator relief pass=%u returnedKiB=%zu\n",action,reclaimed/1024);
    }
}
__attribute__((constructor)) static void setupMemoryObserver(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if(sampleTimer) return;
        sampleTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_global_queue(QOS_CLASS_UTILITY,0));
        dispatch_source_set_timer(sampleTimer,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),NSEC_PER_SEC/4,NSEC_PER_SEC/40);
        dispatch_source_set_event_handler(sampleTimer,^{ @autoreleasepool { reportMemory(); } });
        dispatch_resume(sampleTimer);
    });
}
