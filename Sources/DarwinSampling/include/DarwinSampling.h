#ifndef DARWIN_SAMPLING_H
#define DARWIN_SAMPLING_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

typedef struct {
    pid_t pid;
    pid_t parent;
    uid_t uid;
    uint64_t start_sec;
    uint64_t start_usec;
    bool possible_webkit;
} MBProcess;

typedef struct {
    uint64_t footprint;
    uint64_t resident;
    uint64_t cpu_ticks;
    bool has_footprint;
    bool has_resident;
} MBUsage;

MBProcess *mb_processes(uid_t uid, size_t *count);
void mb_free_processes(MBProcess *processes);
bool mb_process(pid_t pid, MBProcess *process);
int mb_executable(pid_t pid, char *output, uint32_t size);
MBUsage mb_usage(pid_t pid);
double mb_cpu_seconds(uint64_t ticks);
uint64_t mb_resource_coalition(pid_t pid);

#endif
