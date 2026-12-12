#include "DarwinSampling.h"
#include <errno.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/sysctl.h>

MBProcess *mb_processes(uid_t uid, size_t *count) {
    *count = 0;
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)uid};
    for (int attempt = 0; attempt < 3; attempt++) {
        size_t size = 0;
        if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0) return NULL;
        size += 32 * sizeof(struct kinfo_proc);
        struct kinfo_proc *table = malloc(size);
        if (!table) return NULL;
        if (sysctl(mib, 4, table, &size, NULL, 0) != 0) {
            int error = errno;
            free(table);
            if (error == ENOMEM) continue;
            return NULL;
        }

        size_t entries = size / sizeof(*table);
        MBProcess *output = calloc(entries ? entries : 1, sizeof(*output));
        if (output) {
            for (size_t i = 0; i < entries; i++) {
                struct extern_proc *p = &table[i].kp_proc;
                struct eproc *e = &table[i].kp_eproc;
                if (p->p_pid <= 0 || p->p_starttime.tv_sec <= 0) continue;
                output[(*count)++] = (MBProcess){
                    p->p_pid, e->e_ppid, e->e_ucred.cr_uid,
                    (uint64_t)p->p_starttime.tv_sec, (uint64_t)p->p_starttime.tv_usec,
                    strncmp(p->p_comm, "com.apple.WebK", 14) == 0 || strncmp(p->p_comm, "WebKit", 6) == 0
                };
            }
        }
        free(table);
        return output;
    }
    return NULL;
}

void mb_free_processes(MBProcess *processes) { free(processes); }

bool mb_process(pid_t pid, MBProcess *process) {
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        info.pbi_pid != (uint32_t)pid || !info.pbi_start_tvsec) return false;
    *process = (MBProcess){pid, (pid_t)info.pbi_ppid, info.pbi_uid,
                          info.pbi_start_tvsec, info.pbi_start_tvusec, false};
    return true;
}

int mb_executable(pid_t pid, char *output, uint32_t size) {
    return proc_pidpath(pid, output, size);
}

MBUsage mb_usage(pid_t pid) {
    struct rusage_info_v2 usage = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usage) == 0) {
        return (MBUsage){usage.ri_phys_footprint, usage.ri_resident_size,
                         usage.ri_user_time + usage.ri_system_time, true, true};
    }
    struct proc_taskinfo task = {0};
    if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, sizeof(task)) == sizeof(task)) {
        return (MBUsage){0, task.pti_resident_size, 0, false, true};
    }
    return (MBUsage){0};
}

static pthread_once_t mb_timebase_once = PTHREAD_ONCE_INIT;
static double mb_ticks_to_seconds = 0;

static void mb_init_timebase(void) {
    mach_timebase_info_data_t timebase = {0};
    if (mach_timebase_info(&timebase) == KERN_SUCCESS && timebase.denom) {
        mb_ticks_to_seconds = (double)timebase.numer / (double)timebase.denom / 1e9;
    }
}

double mb_cpu_seconds(uint64_t ticks) {
    pthread_once(&mb_timebase_once, mb_init_timebase);
    return (double)ticks * mb_ticks_to_seconds;
}

uint64_t mb_resource_coalition(pid_t pid) {
    // Optional private libproc flavor from XNU proc_info_private.h.
    // Index zero is the resource coalition. Reject unavailable or changed responses.
    enum { pid_coalition_info = 20 };
    uint64_t info[5] = {0};
    if (proc_pidinfo(pid, pid_coalition_info, 0, info, sizeof(info)) != sizeof(info)) return 0;
    return info[0] > 1 ? info[0] : 0;
}
