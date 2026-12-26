#include <inttypes.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>

int main(int argc, char **argv) {
    if (argc != 2) return 2;

    struct rusage_info_v6 usage = {0};
    if (proc_pid_rusage(atoi(argv[1]), RUSAGE_INFO_V6, (rusage_info_t *)&usage) != 0) {
        perror("proc_pid_rusage");
        return 1;
    }

    printf("{\"cpu_ns\":%" PRIu64 ",\"footprint_bytes\":%" PRIu64
           ",\"resident_bytes\":%" PRIu64 ",\"idle_wakeups\":%" PRIu64
           ",\"interrupt_wakeups\":%" PRIu64 ",\"energy_nj\":%" PRIu64 "}\n",
           usage.ri_user_time + usage.ri_system_time, usage.ri_phys_footprint,
           usage.ri_resident_size, usage.ri_pkg_idle_wkups, usage.ri_interrupt_wkups,
           usage.ri_energy_nj);
    return 0;
}
