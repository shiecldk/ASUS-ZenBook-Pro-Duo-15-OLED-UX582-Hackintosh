// Log the processor's power, clocks and temperatures to a CSV file. It takes the options of Intel's PowerLog.
#include "Headers/PowerGadgetLib.h"
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;
static volatile sig_atomic_t stopped;
static void stop(int signal) { stopped = signal; }

static int help(void) {
    fputs("PowerLog [-resolution ms] [-file name] [-verbose] -duration seconds\n"
          "PowerLog [-resolution ms] [-file name] [-verbose] -cmd command\n"
          "It reads every 50 ms and writes to PowerLog.ipg without the first two options.\n"
          "With -cmd it runs until the command ends. The command has to come last.\n", stderr);
    return 2;
}

static void show(PGSampleID last, PGSampleID now) {
    double watts = 0, joules, mean = 0, min, max, celsius = 0, graphics = 0, seconds = 0, percent = 0;
    PGSample_GetTimeInterval(last, now, &seconds);
    PGSample_GetPackagePower(last, now, &watts, &joules);
    PGSample_GetIAFrequency(last, now, &mean, &min, &max);
    PGSample_GetIAUtilization(last, now, &percent);
    PGSample_GetPackageTemperature(now, &celsius);
    PGSample_GetGTFrequency(now, &graphics);
    printf("%.3f s: %.2f W, %.0f C, processor %.0f MHz and %.1f%% busy, graphics %.0f MHz\n", seconds, watts, celsius, mean, percent,
           graphics);
}

int main(int argc, char **argv) {
    char *file = "PowerLog.ipg", **command = NULL;
    double duration = 0, resolution = 50;
    bool verbose = false;
    for (int i = 1; i < argc && !command; ++i) {
        const bool more = i + 1 < argc;
        if (!strcmp(argv[i], "-verbose")) verbose = true;
        else if (!strcmp(argv[i], "-resolution") && more) resolution = atof(argv[++i]);
        else if (!strcmp(argv[i], "-duration") && more) duration = atof(argv[++i]);
        else if (!strcmp(argv[i], "-file") && more) file = argv[++i];
        else if (!strcmp(argv[i], "-cmd") && more) command = argv + i + 1;
        else return help();
    }
    if (resolution < 1 || (duration <= 0 && !command)) return help();

    PGLogID log;
    if (!PG_Initialize()) return fputs("The processor's counters cannot be read\n", stderr), 1;
    if (!PG_StartLog(0, file, &log)) return perror(file), 1;
    signal(SIGINT, stop);
    signal(SIGTERM, stop);
    pid_t child = 0;
    int status = 0;
    char *shell[] = { "/bin/sh", "-c", command ? command[0] : NULL, NULL }; // for a command in quotes, with its arguments
    PGSampleID last = 0, now;
    PG_ReadSample(0, &last);
    PGLog_AddSample(log, last);
    const uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); // stands still while the Mac sleeps
    if (command) {
        char **run = command[1] ? command : shell;
        const int error = posix_spawnp(&child, run[0], NULL, NULL, run, environ);
        if (error) return fprintf(stderr, "%s: %s\n", command[0], strerror(error)), 1;
    }
    for (uint64_t i = 1; !stopped; ++i) {
        // Counted from the start, so that the time a reading takes does not add up.
        const int64_t wait = (int64_t)(start + (uint64_t)(i * resolution * 1e6) - clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
        if (wait > 0) nanosleep(&(struct timespec) { wait / 1000000000, wait % 1000000000 }, NULL);
        const bool ended = child ? waitpid(child, &status, WNOHANG) == child : (i + 1) * resolution > duration * 1000 + 0.001;
        if (PG_ReadSample(0, &now)) {
            PGLog_AddSample(log, now);
            if (verbose) show(last, now);
            PGSample_Release(last);
            last = now;
        }
        if (ended) break;
    }
    if (!PGLog_Stop(log)) return perror(file), 1;
    PG_Shutdown();
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
